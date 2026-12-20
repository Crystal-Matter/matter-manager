require "json"

module App
  # A person who signed in. The first person to sign in is the admin, everyone
  # after them is pending, and sees nothing until an admin makes them a viewer or
  # an admin. Anyone with a Google account can sign in when Google is configured.
  struct User
    include JSON::Serializable

    enum Role
      Admin
      Viewer
      Pending

      def to_json(json : JSON::Builder) : Nil
        json.string(to_s.downcase)
      end
    end

    getter id : Int64
    getter provider : String
    getter uid : String
    getter name : String
    getter email : String?
    getter image : String?
    getter role : Role
    @[JSON::Field(converter: Time::EpochConverter)]
    getter created_at : Time
    @[JSON::Field(converter: Time::EpochConverter)]
    getter last_seen_at : Time
    # whether they're asked for a code from their authenticator app at sign in
    getter? two_factor : Bool

    def initialize(@id, @provider, @uid, @name, @email, @image, @role, @created_at, @last_seen_at, @two_factor = false)
    end

    def admin? : Bool
      role.admin?
    end

    COLUMNS = "id, provider, uid, name, email, image, role, created_at, last_seen_at, " \
              "COALESCE((SELECT enabled FROM two_factor WHERE two_factor.user_id = users.id), 0)"

    def self.from_row(row : DB::ResultSet) : User
      new(
        id: row.read(Int64),
        provider: row.read(String),
        uid: row.read(String),
        name: row.read(String),
        email: row.read(String?),
        image: row.read(String?),
        role: Role.parse(row.read(String)),
        created_at: Time.unix(row.read(Int64)),
        last_seen_at: Time.unix(row.read(Int64)),
        two_factor: row.read(Int64) != 0,
      )
    end

    def self.find?(id : Int64) : User?
      Database.db.query_one?("SELECT #{COLUMNS} FROM users WHERE id = ?", id) { |row| from_row(row) }
    end

    def self.find_by?(provider : String, uid : String) : User?
      Database.db.query_one?("SELECT #{COLUMNS} FROM users WHERE provider = ? AND uid = ?", provider, uid) { |row| from_row(row) }
    end

    def self.all : Array(User)
      Database.db.query_all("SELECT #{COLUMNS} FROM users ORDER BY id") { |row| from_row(row) }
    end

    def self.count : Int64
      Database.db.scalar("SELECT COUNT(*) FROM users").as(Int64)
    end

    # Signs a person in, creating their account on first sign in. The first account
    # created is an admin.
    def self.sign_in(provider : String, uid : String, name : String, email : String?, image : String?) : User
      now = Time.utc.to_unix
      db = Database.db
      # one statement, so two first sign ins at once can't both become admin
      inserted = db.exec(<<-SQL, provider, uid, name, email, image, now, now).rows_affected
        INSERT OR IGNORE INTO users (provider, uid, name, email, image, role, created_at, last_seen_at)
        VALUES (?, ?, ?, ?, ?, CASE WHEN (SELECT COUNT(*) FROM users) = 0 THEN 'admin' ELSE 'pending' END, ?, ?)
        SQL
      if inserted.zero?
        db.exec("UPDATE users SET name = ?, email = ?, image = ?, last_seen_at = ? WHERE provider = ? AND uid = ?",
          name, email, image, now, provider, uid)
      end
      user = db.query_one("SELECT #{COLUMNS} FROM users WHERE provider = ? AND uid = ?", provider, uid) { |row| from_row(row) }
      Log.info { "#{name} (#{provider}) signed in for the first time as #{user.role.to_s.downcase}" } unless inserted.zero?
      user
    end

    def self.update_role(id : Int64, role : Role) : User?
      Database.db.exec("UPDATE users SET role = ? WHERE id = ?", role.to_s.downcase, id)
      find?(id)
    end

    def self.admin_count : Int64
      Database.db.scalar("SELECT COUNT(*) FROM users WHERE role = ?", "admin").as(Int64)
    end

    def self.delete(id : Int64) : Nil
      Database.db.exec("DELETE FROM users WHERE id = ?", id)
      Setting[sessions_key(id)] = nil
    end

    # Sessions that began before this unix time are over. Session cookies can't be
    # taken back, so signing out ends every session the person has.
    def self.sessions_valid_from(id : Int64) : Int64
      Setting[sessions_key(id)]?.try(&.to_i64?) || 0_i64
    end

    def self.end_sessions(id : Int64) : Nil
      Setting[sessions_key(id)] = Time.utc.to_unix.to_s
    end

    private def self.sessions_key(id : Int64) : String
      "sessions_from.#{id}"
    end
  end
end
