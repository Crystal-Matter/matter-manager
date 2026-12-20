require "db"
require "sqlite3"
require "file_utils"

module App
  # The manager's SQLite database: users, API tokens, installed bridges and settings
  module Database
    MIGRATIONS = [
      <<-SQL,
        CREATE TABLE IF NOT EXISTS users (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          provider TEXT NOT NULL,
          uid TEXT NOT NULL,
          name TEXT NOT NULL,
          email TEXT,
          image TEXT,
          role TEXT NOT NULL,
          created_at INTEGER NOT NULL,
          last_seen_at INTEGER NOT NULL,
          UNIQUE (provider, uid)
        )
        SQL
      <<-SQL,
        CREATE TABLE IF NOT EXISTS api_tokens (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          user_id INTEGER NOT NULL REFERENCES users (id) ON DELETE CASCADE,
          name TEXT NOT NULL,
          digest TEXT NOT NULL UNIQUE,
          created_at INTEGER NOT NULL,
          last_used_at INTEGER
        )
        SQL
      <<-SQL,
        CREATE TABLE IF NOT EXISTS bridges (
          id TEXT PRIMARY KEY,
          repository TEXT NOT NULL UNIQUE,
          branch TEXT,
          port INTEGER NOT NULL UNIQUE,
          node_id INTEGER NOT NULL UNIQUE,
          commissioned INTEGER NOT NULL DEFAULT 0,
          created_at INTEGER NOT NULL
        )
        SQL
      <<-SQL,
        CREATE TABLE IF NOT EXISTS settings (
          key TEXT PRIMARY KEY,
          value TEXT NOT NULL
        )
        SQL
      # optional two-factor sign in, see `TwoFactor`. `recovery` is a JSON array of
      # the digests of unused recovery codes
      <<-SQL,
        CREATE TABLE IF NOT EXISTS two_factor (
          user_id INTEGER PRIMARY KEY REFERENCES users (id) ON DELETE CASCADE,
          secret TEXT NOT NULL,
          enabled INTEGER NOT NULL DEFAULT 0,
          last_step INTEGER NOT NULL DEFAULT 0,
          recovery TEXT NOT NULL DEFAULT '[]',
          created_at INTEGER NOT NULL
        )
        SQL
    ]

    @@db : DB::Database? = nil

    def self.connect(path : String = File.join(STATE_PATH, "manager.db")) : DB::Database
      close
      FileUtils.mkdir_p(File.dirname(path)) unless path == ":memory:"
      # a single connection: SQLite serialises writes anyway, and `:memory:`
      # databases exist per connection
      db = DB.open("sqlite3://#{path}?max_pool_size=1&initial_pool_size=1&max_idle_pool_size=1")
      db.exec "PRAGMA foreign_keys = ON"
      db.exec "PRAGMA journal_mode = WAL" unless path == ":memory:"
      MIGRATIONS.each { |sql| db.exec sql }
      @@db = db
    end

    def self.db : DB::Database
      @@db || raise "database not connected, call App::Database.connect"
    end

    # Writes a consistent copy of the database to *path*, while it's in use
    def self.snapshot(path : String) : Nil
      db.exec "VACUUM INTO ?", path
    end

    def self.close : Nil
      @@db.try &.close
      @@db = nil
    end
  end
end
