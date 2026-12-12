require "json"
require "random/secure"
require "digest/sha256"

module App
  # A personal access token, used by MCP clients and scripts as a bearer token. It
  # acts as the user who created it, with their current role. Only a digest is
  # stored, the token itself is shown once, when it's created.
  struct ApiToken
    include JSON::Serializable

    PREFIX = "mm_"

    getter id : Int64
    getter user_id : Int64
    getter name : String
    @[JSON::Field(converter: Time::EpochConverter)]
    getter created_at : Time
    @[JSON::Field(converter: Time::EpochConverter)]
    getter last_used_at : Time?

    def initialize(@id, @user_id, @name, @created_at, @last_used_at)
    end

    COLUMNS = "id, user_id, name, created_at, last_used_at"

    def self.from_row(row : DB::ResultSet) : ApiToken
      new(
        id: row.read(Int64),
        user_id: row.read(Int64),
        name: row.read(String),
        created_at: Time.unix(row.read(Int64)),
        last_used_at: row.read(Int64?).try { |seconds| Time.unix(seconds) },
      )
    end

    def self.digest(token : String) : String
      Digest::SHA256.hexdigest(token)
    end

    # Creates a token, returning it with the secret that's only available now
    def self.create(user_id : Int64, name : String) : {ApiToken, String}
      secret = "#{PREFIX}#{Random::Secure.urlsafe_base64(32)}"
      now = Time.utc.to_unix
      result = Database.db.exec(
        "INSERT INTO api_tokens (user_id, name, digest, created_at) VALUES (?, ?, ?, ?)",
        user_id, name, digest(secret), now)
      {new(result.last_insert_id, user_id, name, Time.unix(now), nil), secret}
    end

    def self.for_user(user_id : Int64) : Array(ApiToken)
      Database.db.query_all("SELECT #{COLUMNS} FROM api_tokens WHERE user_id = ? ORDER BY id", user_id) { |row| from_row(row) }
    end

    # The user a token belongs to, recording that it was used
    def self.authenticate(secret : String) : User?
      return unless secret.starts_with?(PREFIX)
      db = Database.db
      id, user_id = db.query_one?("SELECT id, user_id FROM api_tokens WHERE digest = ?", digest(secret), as: {Int64, Int64}) || return
      db.exec("UPDATE api_tokens SET last_used_at = ? WHERE id = ?", Time.utc.to_unix, id)
      User.find?(user_id)
    end

    def self.delete(user_id : Int64, id : Int64) : Bool
      !Database.db.exec("DELETE FROM api_tokens WHERE id = ? AND user_id = ?", id, user_id).rows_affected.zero?
    end
  end
end
