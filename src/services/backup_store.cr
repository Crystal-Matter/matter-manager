require "tasker"
require "file_utils"
require "../staged_restore"

module App
  # Backs up the manager and its bridges to zip files in `BACKUPS_PATH`, on demand
  # and on a cron schedule, and restores them.
  #
  # A backup holds everything in MANAGER_HOME but the backups themselves: the
  # database, the Matter fabric and each bridge's checkout, configuration and
  # Matter state, so a restored manager keeps every pairing. The manager's
  # docker-compose.yml and .env are included when they're mounted at INSTALL_PATH.
  # The layout matches scripts/backup.sh, so either can be restored by the other.
  class BackupStore
    Log = App::Log.for("backups")

    CRON_SETTING = "backup_cron"
    KEEP_SETTING = "backup_keep"
    DEFAULT_KEEP =   5
    MAXIMUM_KEEP = 100

    KINDS        = {"manual", "automatic", "uploaded", "before-restore"}
    NAME_PATTERN = /\Amatter-manager-(\d{8}-\d{6})-(manual|automatic|uploaded|before-restore)\.(zip|tar\.gz)\z/
    TIME_FORMAT  = "%Y%m%d-%H%M%S"

    # the largest backup that can be uploaded
    MAXIMUM_UPLOAD = 4_i64 * 1024 * 1024 * 1024

    class Invalid < ArgumentError
    end

    # A backup in BACKUPS_PATH
    struct Backup
      include JSON::Serializable

      getter name : String
      @[JSON::Field(converter: Time::EpochConverter)]
      getter created_at : Time
      # manual, automatic, uploaded or before-restore
      getter kind : String
      # in bytes
      getter size : Int64

      def initialize(@name, @created_at, @kind, @size)
      end

      def self.from(path : String) : Backup?
        name = File.basename(path)
        match = NAME_PATTERN.match(name) || return
        info = File.info?(path) || return
        created = Time.parse_utc(match[1], TIME_FORMAT) rescue info.modification_time
        new(name, created, match[2], info.size)
      end
    end

    # The backups, the automatic backup settings and what's happening
    @[JSON::Serializable::Options(emit_nulls: true)]
    struct State
      include JSON::Serializable

      getter backups : Array(Backup)
      # the cron line automatic backups run on, nil when they're off
      getter schedule : String?
      # how many automatic backups are kept, older ones are removed
      getter keep : Int32
      @[JSON::Field(converter: Time::EpochConverter)]
      getter next_backup : Time?
      # the time zone cron lines are read in, set with TZ
      getter time_zone : String
      # whether backups include the manager's docker-compose.yml and .env
      getter? includes_settings : Bool
      getter? creating : Bool
      getter? restoring : Bool
      # why the last automatic backup failed
      getter last_error : String?

      def initialize(@backups, @schedule, @keep, @next_backup, @time_zone, @includes_settings, @creating, @restoring, @last_error)
      end
    end

    getter? creating = false
    getter? restoring = false
    getter last_error : String? = nil
    getter cron_task : Tasker::CRON(Nil)? = nil
    @lock = Mutex.new
    @work_lock = Mutex.new

    def initialize(@manager : BridgeManager, @location : Time::Location = Time::Location.local,
                   @directory : String = BACKUPS_PATH)
    end

    def start : Nil
      Dir.mkdir_p(@directory)
      clean_up_work
      begin
        schedule(Setting[CRON_SETTING]?)
      rescue error : ArgumentError
        Log.error { "automatic backups are off, their schedule is invalid: #{error.message}" }
      end
    end

    def stop : Nil
      @lock.synchronize do
        @cron_task.try &.cancel
        @cron_task = nil
      end
    end

    def state : State
      State.new(
        backups: list,
        schedule: Setting[CRON_SETTING]?,
        keep: keep,
        next_backup: @cron_task.try(&.next_scheduled),
        time_zone: @location.name,
        includes_settings: File::Info.readable?(File.join(INSTALL_PATH, ".env")),
        creating: creating?,
        restoring: restoring?,
        last_error: @last_error,
      )
    end

    def keep : Int32
      Setting[KEEP_SETTING]?.try(&.to_i?) || DEFAULT_KEEP
    end

    # Saves the automatic backup settings and replaces the running schedule. A nil
    # schedule turns automatic backups off.
    def configure(line : String?, keep : Int32? = nil) : Nil
      if keep && !(1..MAXIMUM_KEEP).includes?(keep)
        raise Invalid.new("keep between 1 and #{MAXIMUM_KEEP} automatic backups")
      end
      line = line.try { |text| UpdateScheduler.normalise(text, @location, "backups") }
      schedule(line)
      Setting[CRON_SETTING] = line
      Setting[KEEP_SETTING] = keep.to_s if keep
      prune
      publish
    end

    private def schedule(line : String?) : Nil
      @lock.synchronize do
        @cron_task.try &.cancel
        @cron_task = nil
        if line
          UpdateScheduler.normalise(line, @location, "backups")
          @cron_task = Tasker.cron(line, @location) { spawn { automatic }; nil }
          Log.info { "automatic backups run on #{line}, next at #{@cron_task.try(&.next_scheduled)}" }
        else
          Log.info { "automatic backups are off" }
        end
      end
    end

    def list : Array(Backup)
      return [] of Backup unless Dir.exists?(@directory)
      Dir.children(@directory)
        .compact_map { |name| Backup.from(File.join(@directory, name)) }
        .sort_by! { |backup| {backup.created_at, backup.name} }
        .reverse!
    end

    # The path of a backup, checking the name so it can't point elsewhere
    def path(name : String) : String
      raise BridgeManager::NotFound.new("there's no backup #{name}") unless NAME_PATTERN.matches?(name)
      path = File.join(@directory, name)
      raise BridgeManager::NotFound.new("there's no backup #{name}") unless File.file?(path)
      path
    end

    def delete(name : String) : Nil
      File.delete(path(name))
      publish
    end

    private def automatic : Nil
      create("automatic")
      @last_error = nil
    rescue error
      @last_error = "the automatic backup at #{Time.local(@location).to_s("%-d %B %-I:%M %P")} failed: #{error.message}"
      Log.error(exception: error) { "automatic backup failed" }
      publish
    end

    # Makes a backup while everything keeps running. The database is copied with
    # VACUUM INTO, and the Matter storage files are replaced atomically by their
    # writers, so each file is copied whole.
    def create(kind : String = "manual") : Backup
      raise ArgumentError.new("unknown kind of backup #{kind}") unless KINDS.includes?(kind)
      busy = @work_lock.synchronize do
        next true if @creating || @restoring
        @creating = true
        false
      end
      raise BridgeManager::Conflict.new("a backup or restore is already running") if busy
      publish
      begin
        backup = write(kind)
        prune if kind == "automatic"
        Log.info { "made the #{kind} backup #{backup.name}" }
        backup
      ensure
        @creating = false
        publish
      end
    end

    private def write(kind : String) : Backup
      Dir.mkdir_p(@directory)
      work = File.join(@directory, ".work-#{Random::Secure.hex(6)}")
      root = File.join(work, "matter-backup")
      home = File.join(root, "home")
      Dir.mkdir_p(home)
      begin
        copy_home(home)
        copy_install(File.join(root, "install"))
        running = @manager.all.select(&.running?).map(&.id)
        File.write(File.join(root, "backup-info"), BackupInfo.new({
          "format"       => BackupInfo::FORMAT.to_s,
          "created"      => Time.utc.to_rfc3339,
          "hostname"     => System.hostname,
          "manager_home" => MANAGER_HOME,
          "running"      => running.join(' '),
          "source"       => "#{NAME} #{VERSION}",
        }).to_s)

        name = free_name(kind, "zip")
        partial = File.join(work, "#{name}.partial")
        # -y keeps symlinks as links, zip keeps each file's permissions
        Command.run(ZIP_BIN, ["-r", "-y", "-q", partial, "matter-backup"], chdir: work).check!
        File.chmod(partial, 0o600)
        target = File.join(@directory, name)
        File.rename(partial, target)
        Backup.from(target) || raise "the backup #{name} disappeared"
      ensure
        FileUtils.rm_rf(work)
      end
    end

    # Everything in MANAGER_HOME but the backups, with the database as a snapshot
    private def copy_home(home : String) : Nil
      Dir.each_child(MANAGER_HOME) do |child|
        next if StagedRestore::KEEP.includes?(child)
        source = File.join(MANAGER_HOME, child)
        # a file can be replaced as it's copied, try again once
        result = Command.run("cp", ["-a", source, home])
        result = Command.run("cp", ["-a", source, home]) unless result.success
        result.check!
      end
      state = File.join(home, File.basename(STATE_PATH))
      {"manager.db", "manager.db-wal", "manager.db-shm", "manager.db-journal"}.each do |file|
        File.delete?(File.join(state, file))
      end
      Dir.mkdir_p(state)
      Database.snapshot(File.join(state, "manager.db"))
      # temporary files writers were part way through
      Dir.glob(File.join(home, "**", "*.tmp"), match: :dot_files) { |path| File.delete?(path) }
    end

    private def copy_install(install : String) : Nil
      files = {"docker-compose.yml", ".env"}.map { |file| File.join(INSTALL_PATH, file) }.select { |path| File::Info.readable?(path) }
      return if files.empty?
      Dir.mkdir_p(install)
      files.each { |path| FileUtils.cp(path, File.join(install, File.basename(path))) }
    end

    private def free_name(kind : String, extension : String) : String
      time = Time.utc
      loop do
        name = "matter-manager-#{time.to_s(TIME_FORMAT)}-#{kind}.#{extension}"
        return name unless File.exists?(File.join(@directory, name))
        time += 1.second
      end
    end

    # Removes the oldest automatic backups beyond the number to keep. Backups made
    # by hand, uploaded or made before a restore stay until they're deleted.
    def prune : Nil
      list.select { |backup| backup.kind == "automatic" }.skip(keep).each do |backup|
        File.delete?(File.join(@directory, backup.name))
        Log.info { "removed the old automatic backup #{backup.name}" }
      end
    end

    private def clean_up_work : Nil
      Dir.glob(File.join(@directory, ".work-*"), File.join(@directory, ".upload-*"), match: :dot_files) do |path|
        FileUtils.rm_rf(path)
      end
    end

    # -- restoring --

    # Saves an uploaded backup, checks it and restores it
    def restore_upload(body : IO) : State
      Dir.mkdir_p(@directory)
      upload = File.join(@directory, ".upload-#{Random::Secure.hex(6)}")
      begin
        File.open(upload, "w", perm: 0o600) do |file|
          copied = IO.copy(body, file, MAXIMUM_UPLOAD + 1)
          raise Invalid.new("backups can be at most #{MAXIMUM_UPLOAD // 1024 // 1024 // 1024} GB") if copied > MAXIMUM_UPLOAD
          raise Invalid.new("the file is empty") if copied.zero?
        end
        extension = archive_type(upload) == :zip ? "zip" : "tar.gz"
        name = free_name("uploaded", extension)
        File.rename(upload, File.join(@directory, name))
        publish
        restore(name)
      ensure
        File.delete?(upload)
      end
    end

    # Restores a backup: stages it, backs up the current state, removes the current
    # bridges' containers and exits. Docker starts the manager again, and it swaps
    # the staged files in as it starts, then starts the bridges that were running.
    def restore(name : String) : State
      source = path(name)
      busy = @work_lock.synchronize do
        next true if @creating || @restoring
        @restoring = true
        false
      end
      raise BridgeManager::Conflict.new("a backup or restore is already running") if busy
      publish
      begin
        stage(source)
        # nothing changes until the backup checks out, then the current state is kept
        before = write("before-restore")
        Log.info { "backed up the current state to #{before.name} before restoring" }
        publish
        @manager.all.each do |bridge|
          bridge.stop_supervising
          bridge.compose(["down", "--remove-orphans"]) if bridge.manifest
        rescue error
          Log.warn(exception: error) { "#{bridge.id}: couldn't remove its containers for the restore" }
        end
        File.touch(File.join(RESTORE_PATH, StagedRestore::READY))
      rescue error
        @restoring = false
        FileUtils.rm_rf(RESTORE_PATH)
        publish
        raise error
      end
      Log.info { "restoring #{name}, the manager restarts to finish" }
      spawn(name: "restart for restore") do
        sleep 1.second
        exit 0
      end
      state
    end

    # Unpacks a backup into RESTORE_PATH and checks it's one
    private def stage(source : String) : Nil
      FileUtils.rm_rf(RESTORE_PATH)
      Dir.mkdir_p(RESTORE_PATH)
      case archive_type(source)
      when :zip
        Command.run(UNZIP_BIN, ["-q", source, "-d", RESTORE_PATH]).check!
      when :gzip
        Command.run(TAR_BIN, ["-xzf", source, "-C", RESTORE_PATH]).check!
      else
        raise Invalid.new("that isn't a matter-manager backup, it should be a .zip or .tar.gz file")
      end
      root = File.join(RESTORE_PATH, "matter-backup")
      info_path = File.join(root, "backup-info")
      raise Invalid.new("that isn't a matter-manager backup, it has no backup-info") unless File.file?(info_path)
      info = BackupInfo.parse(File.read(info_path))
      unless info.format == BackupInfo::FORMAT
        raise Invalid.new("that backup was made by a newer manager, upgrade this one first")
      end
      unless File.directory?(File.join(root, "home", File.basename(STATE_PATH)))
        raise Invalid.new("that backup has no manager state to restore")
      end
    end

    private def archive_type(path : String) : Symbol?
      magic = Bytes.new(4)
      read = File.open(path, &.read(magic))
      return :zip if read >= 4 && magic[0, 4] == Bytes[0x50, 0x4b, 0x03, 0x04]
      return :gzip if read >= 2 && magic[0, 2] == Bytes[0x1f, 0x8b]
      nil
    end

    private def publish : Nil
      @manager.hub.publish("backups", state)
    end
  end
end
