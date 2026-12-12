module App
  # Manager settings changed in the UI, such as the auto-update schedule
  module Setting
    def self.[]?(key : String) : String?
      Database.db.query_one?("SELECT value FROM settings WHERE key = ?", key, as: String)
    end

    # nil removes the setting
    def self.[]=(key : String, value : String?) : String?
      if value
        Database.db.exec("INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value", key, value)
      else
        Database.db.exec("DELETE FROM settings WHERE key = ?", key)
      end
      value
    end
  end
end
