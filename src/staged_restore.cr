require "file_utils"
require "./constants"

module App
  # The backup-info file at the root of a backup: key=value lines
  struct BackupInfo
    FORMAT = 1

    getter values : Hash(String, String)

    def initialize(@values : Hash(String, String))
    end

    def self.parse(text : String) : BackupInfo
      values = text.each_line.compact_map do |line|
        key, separator, value = line.partition('=')
        {key.strip, value.strip} unless separator.empty? || key.blank?
      end.to_h
      new(values)
    end

    def to_s(io : IO) : Nil
      @values.each { |key, value| io << key << '=' << value << '\n' }
    end

    def format : Int32?
      @values["format"]?.try(&.to_i?)
    end

    # the bridges that were running when the backup was made
    def running : Array(String)
      (@values["running"]? || "").split(' ', remove_empty: true)
    end
  end

  # A restore is staged in `RESTORE_PATH` by `Backups#restore`, then the manager
  # exits and Docker starts it again. The staged files replace the current ones
  # here, before the database and session secret are opened.
  module StagedRestore
    # MANAGER_HOME entries a restore leaves alone
    KEEP    = {"backups", ".restore"}
    READY   = "ready"
    CLEARED = "cleared"

    # the bridges to start once the manager is up, set when a restore was applied
    class_getter running : Array(String)? = nil

    def self.ready?(staging : String = RESTORE_PATH) : Bool
      File.exists?(File.join(staging, READY))
    end

    # Swaps in a staged restore. Safe to run again if it was interrupted: the
    # current files are only removed once, then the staged ones are moved in.
    def self.apply(home : String = MANAGER_HOME, staging : String = RESTORE_PATH) : Bool
      return false unless ready?(staging)
      root = File.join(staging, "matter-backup")
      source = File.join(root, "home")
      info = BackupInfo.parse(File.read(File.join(root, "backup-info")))
      puts "Restoring the backup made #{info.values["created"]?} on #{info.values["hostname"]?}"

      cleared = File.join(staging, CLEARED)
      unless File.exists?(cleared)
        Dir.each_child(home) do |child|
          FileUtils.rm_rf(File.join(home, child)) unless KEEP.includes?(child)
        end
        File.touch(cleared)
      end
      Dir.each_child(source) do |child|
        File.rename(File.join(source, child), File.join(home, child)) unless KEEP.includes?(child)
      end
      FileUtils.rm_rf(staging)
      @@running = info.running
      true
    end
  end
end
