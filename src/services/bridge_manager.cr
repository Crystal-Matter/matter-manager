require "file_utils"
require "uri"
require "socket"

module App
  # The installed bridges and the services they share
  class BridgeManager
    Log = App::Log.for("bridges")

    class NotFound < Exception
    end

    class Conflict < Exception
    end

    class_getter! instance : BridgeManager

    getter docker : Docker
    getter matter : MatterController
    getter hub : StatusHub
    getter updates : UpdateScheduler { UpdateScheduler.new(self) }
    getter backups : BackupStore { BackupStore.new(self) }
    getter manager_update : ManagerUpdate { ManagerUpdate.new(docker) }

    @bridges = {} of String => Bridge
    @lock = Mutex.new
    @install_lock = Mutex.new

    def initialize(@docker : Docker, @matter : MatterController, @hub : StatusHub)
    end

    def self.start(docker = Docker.new, matter = MatterController.new, hub = StatusHub.new) : BridgeManager
      bridges = new(docker, matter, hub)
      @@instance = bridges
      bridges.load
      bridges.watch_docker_events
      bridges.updates.start
      bridges.backups.start
      bridges
    end

    # Loads the installed bridges and starts supervising them
    def load : Nil
      Dir.mkdir_p(BRIDGES_PATH)
      BridgeRecord.all.each do |record|
        bridge = Bridge.new(record, self)
        bridge.override_changed = (bridge.write_override rescue false)
        @lock.synchronize { @bridges[record.id] = bridge }
        spawn(name: "supervise #{record.id}") { bridge.supervise }
      end
    end

    # After a restore: writes each bridge's .env for this server's user, and starts
    # the bridges that were running when the backup was made
    def finish_restore(running : Array(String)? = StagedRestore.running) : Nil
      return unless running
      all.each do |bridge|
        next unless bridge.manifest
        write_env(bridge)
        bridge.start if running.includes?(bridge.id)
      rescue error
        Log.warn(exception: error) { "#{bridge.id}: couldn't restore it" }
      end
    end

    def all : Array(Bridge)
      @lock.synchronize { @bridges.values }
    end

    def find(id : String) : Bridge
      @lock.synchronize { @bridges[id]? } || raise NotFound.new("there's no bridge #{id}")
    end

    # Normalises `owner/repo` shorthand to a GitHub URL
    def self.repository_url(repository : String) : String
      repository = repository.strip
      if repository.matches?(/\A[\w.-]+\/[\w.-]+\z/)
        "https://github.com/#{repository.rchop(".git")}"
      else
        uri = URI.parse(repository)
        unless {"https", "http", "ssh", "git", "file"}.includes?(uri.scheme) || repository.matches?(/\A[\w.-]+@[\w.-]+:/)
          raise ArgumentError.new("#{repository} isn't a git repository URL")
        end
        repository.rchop('/')
      end
    end

    # Clones a bridge repository and prepares it to run: its `.env`, a Matter port
    # and a starting configuration copied from the example. The bridge isn't
    # started, it usually needs configuring first.
    def install(repository : String, branch : String? = nil) : Bridge
      url = BridgeManager.repository_url(repository)
      branch = branch.try(&.strip).presence
      # git would read a branch that starts with a dash as one of its options
      if branch && !branch.matches?(/\A[\w.\/+@][\w.\/+@-]*\z/)
        raise ArgumentError.new("#{branch} isn't a branch or tag name")
      end
      @install_lock.synchronize do
        if existing = BridgeRecord.find_by_repository?(url)
          raise Conflict.new("#{url} is already installed as #{existing.id}")
        end
        staging = File.join(BRIDGES_PATH, ".clone-#{Random::Secure.hex(6)}")
        begin
          args = ["clone", "--depth", "1"]
          args.concat ["--branch", branch] if branch
          Command.git(args + ["--", url, staging]).check!
          manifest = Manifest.load(staging)
          id = manifest.name
          if @lock.synchronize { @bridges.has_key?(id) } || BridgeRecord.find?(id)
            raise Conflict.new("a bridge named #{id} is already installed")
          end
          directory = File.join(BRIDGES_PATH, id)
          FileUtils.rm_rf(directory) if File.exists?(directory)
          File.rename(staging, directory)

          if (config = manifest.config) && (example = config.example)
            target = File.join(directory, config.file)
            FileUtils.cp(File.join(directory, example), target) unless File.exists?(target)
          end
          manifest.storage.try { |storage| Dir.mkdir_p(File.join(directory, storage)) }

          record = BridgeRecord.create(id, url, branch, free_port(manifest.matter.default_port))
          bridge = Bridge.new(record, self)
          write_env(bridge)
          @lock.synchronize { @bridges[id] = bridge }
          spawn(name: "supervise #{id}") { bridge.supervise }
          Log.info { "installed #{id} from #{url} on Matter port #{record.port}" }
          bridge.publish(force: true)
          bridge
        ensure
          FileUtils.rm_rf(staging) if staging && File.exists?(staging)
        end
      end
    end

    # Stops and removes a bridge, its container, configuration and Matter state
    def uninstall(id : String) : Nil
      bridge = find(id)
      bridge.perform("removing", wait: true) do
        bridge.link.leave_fabric if bridge.record.commissioned? && bridge.running?
        bridge.compose(["down", "--remove-orphans"]) if bridge.manifest
      end
      bridge.stop_supervising
      @lock.synchronize { @bridges.delete(id) }
      BridgeRecord.delete(id)
      Setting["stale_images.#{id}"] = nil
      FileUtils.rm_rf(bridge.directory)
      @hub.publish("removed", {id: id})
      Log.info { "removed #{id}" }
    end

    # Changes the Matter port a bridge listens on
    def change_port(id : String, port : Int32) : Bridge
      raise ArgumentError.new("the port must be between 1024 and 65535") unless 1024 <= port <= 65_535
      bridge = find(id)
      return bridge if bridge.record.port == port
      raise Conflict.new("port #{port} is used by another bridge") if BridgeRecord.used_ports.includes?(port)
      BridgeRecord.update_port(id, port)
      bridge.record = BridgeRecord.find?(id) || bridge.record
      write_env(bridge)
      bridge.link.disconnect
      bridge.restart if bridge.running?
      bridge
    end

    # Writes the bridge's `.env`: the compose project, Matter port, user and the
    # manifest's environment settings
    def write_env(bridge : Bridge, settings : Hash(String, String)? = nil) : Nil
      manifest = bridge.manifest!
      path = File.join(bridge.directory, ".env")
      saved = BridgeConfig.read_env(path)
      settings ||= manifest.env.to_h { |setting| {setting.name, saved[setting.name]? || setting.default || ""} }
      env = {
        "COMPOSE_PROJECT_NAME"   => bridge.project,
        manifest.matter.port_env => bridge.record.port.to_s,
        "MATTER_UID"             => BRIDGE_UID,
        "MATTER_GID"             => BRIDGE_GID,
        "LOG_LEVEL"              => saved["LOG_LEVEL"]? || "info",
      }
      settings.each { |key, value| env[key] = value }
      content = String.build do |io|
        io << "# Written by #{NAME}, settings are changed in its UI\n"
        env.each { |key, value| io << key << '=' << quote(value) << '\n' }
      end
      BridgeConfig.write_atomically(path, content)
    end

    private def quote(value : String) : String
      return value if value.matches?(/\A[\w.\/:@+-]*\z/)
      %("#{value.gsub('\\', "\\\\").gsub('"', "\\\"").gsub('$', "\\$")}")
    end

    # The first port from the bridge's preferred port that no bridge uses and
    # nothing else on the host is bound to
    def free_port(preferred : Int32) : Int32
      used = BridgeRecord.used_ports
      port = {preferred, FIRST_MATTER_PORT}.max
      while used.includes?(port) || !udp_port_free?(port)
        port += 1
      end
      port
    end

    private def udp_port_free?(port : Int32) : Bool
      socket = UDPSocket.new(Socket::Family::INET6)
      socket.bind("::", port)
      true
    rescue Socket::BindError
      false
    ensure
      socket.try &.close
    end

    # Wakes a bridge's supervisor whenever Docker reports a change to its container
    def watch_docker_events : Nil
      spawn(name: "docker events") do
        loop do
          begin
            @docker.stream_events do |event|
              project = event["Actor"]?.try(&.["Attributes"]?).try(&.["com.docker.compose.project"]?).try(&.as_s?)
              next unless project && project.starts_with?("mm-")
              @lock.synchronize { @bridges[project.lchop("mm-")]? }.try &.wake
            end
          rescue error
            Log.debug { "docker events stopped: #{error.message}" }
          end
          sleep 5.seconds
        end
      end
    end
  end
end
