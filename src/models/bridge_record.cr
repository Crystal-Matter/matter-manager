require "json"

module App
  # An installed bridge: the repository it was cloned from, the Matter port it was
  # given and the Node ID it has on the manager's fabric
  struct BridgeRecord
    include JSON::Serializable

    # Node IDs on the manager's fabric start here, the first bridge is 0x1001
    NODE_ID_BASE = 0x1000_i64

    getter id : String
    getter repository : String
    getter branch : String?
    getter port : Int32
    getter node_id : Int64
    getter? commissioned : Bool
    @[JSON::Field(converter: Time::EpochConverter)]
    getter created_at : Time

    def initialize(@id, @repository, @branch, @port, @node_id, @commissioned, @created_at)
    end

    COLUMNS = "id, repository, branch, port, node_id, commissioned, created_at"

    def self.from_row(row : DB::ResultSet) : BridgeRecord
      new(
        id: row.read(String),
        repository: row.read(String),
        branch: row.read(String?),
        port: row.read(Int64).to_i32,
        node_id: row.read(Int64),
        commissioned: row.read(Int64) != 0,
        created_at: Time.unix(row.read(Int64)),
      )
    end

    def self.all : Array(BridgeRecord)
      Database.db.query_all("SELECT #{COLUMNS} FROM bridges ORDER BY created_at, id") { |row| from_row(row) }
    end

    def self.find?(id : String) : BridgeRecord?
      Database.db.query_one?("SELECT #{COLUMNS} FROM bridges WHERE id = ?", id) { |row| from_row(row) }
    end

    def self.find_by_repository?(repository : String) : BridgeRecord?
      Database.db.query_one?("SELECT #{COLUMNS} FROM bridges WHERE repository = ?", repository) { |row| from_row(row) }
    end

    def self.used_ports : Array(Int32)
      Database.db.query_all("SELECT port FROM bridges", as: Int64).map(&.to_i32)
    end

    def self.create(id : String, repository : String, branch : String?, port : Int32) : BridgeRecord
      Database.db.exec(<<-SQL, id, repository, branch, port, NODE_ID_BASE, Time.utc.to_unix)
        INSERT INTO bridges (id, repository, branch, port, node_id, commissioned, created_at)
        VALUES (?, ?, ?, ?, (SELECT COALESCE(MAX(node_id), ?) + 1 FROM bridges), 0, ?)
        SQL
      find?(id) || raise "bridge #{id} was not saved"
    end

    def self.update_port(id : String, port : Int32) : Nil
      Database.db.exec("UPDATE bridges SET port = ? WHERE id = ?", port, id)
    end

    def self.mark_commissioned(id : String, commissioned : Bool) : Nil
      Database.db.exec("UPDATE bridges SET commissioned = ? WHERE id = ?", commissioned ? 1 : 0, id)
    end

    def self.delete(id : String) : Nil
      Database.db.exec("DELETE FROM bridges WHERE id = ?", id)
    end
  end
end
