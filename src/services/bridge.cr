require "json"
require "yaml"
require "qr-code"

module App
  # An installed bridge: its checkout, container and Matter node
  class Bridge
    Log = App::Log.for("bridge")

    # How long a pairing window opened for a home controller stays open, the
    # longest Matter allows
    PAIRING_WINDOW = 900_u16

    # BridgeManager print this line while they aren't commissioned, see docs/bridge-development.md
    PAIRING_CODE_LINE = /manual pairing code:?\s*\[?(\d{4}-?\d{3}-?\d{4}|\d{11})\]?/i

    struct ContainerStatus
      include JSON::Serializable

      getter id : String
      getter name : String
      getter image : String
      getter state : String
      getter? running : Bool
      getter restart_count : Int32
      getter started_at : String?
      getter health : String?
      getter error : String?
      getter? tty : Bool

      def initialize(@id, @name, @image, @state, @running, @restart_count, @started_at, @health, @error, @tty)
      end

      def started_time : Time?
        started_at.try { |stamp| Time::Format::RFC_3339.parse(stamp) rescue nil }
      end
    end

    struct Pairing
      include JSON::Serializable

      getter manual_code : String
      getter qr_payload : String
      getter qr_svg : String
      @[JSON::Field(converter: Time::EpochConverter)]
      getter expires_at : Time

      def initialize(@manual_code, @qr_payload, @qr_svg, @expires_at)
      end

      def expired? : Bool
        Time.utc >= expires_at
      end
    end

    struct MatterStatus
      include JSON::Serializable

      getter node_id : String
      getter? commissioned : Bool
      getter? connected : Bool
      getter error : String?
      @[JSON::Field(converter: Time::EpochConverter)]
      getter updated_at : Time?
      getter vendor_name : String?
      getter product_name : String?
      getter software_version : String?
      getter admins : Array(DeviceModel::Admin)
      getter? pairing_window_open : Bool

      def initialize(@node_id, @commissioned, @connected, @error, @updated_at, @vendor_name, @product_name,
                     @software_version, @admins, @pairing_window_open)
      end
    end

    struct DeviceCounts
      include JSON::Serializable
      getter total : Int32
      getter responding : Int32

      def initialize(@total, @responding)
      end
    end

    # Everything the UI and MCP clients show about a bridge
    struct Status
      include JSON::Serializable

      getter id : String
      getter title : String
      getter description : String?
      getter repository : String
      getter branch : String?
      getter image : String?
      getter port : Int32
      getter? configured : Bool
      getter config_errors : Array(String)
      getter manifest_error : String?
      # what the manager is doing to the bridge right now: installing, starting, ...
      getter operation : String?
      getter operation_error : String?
      getter container : ContainerStatus?
      getter matter : MatterStatus
      getter pairing : Pairing?
      getter devices : DeviceCounts

      def initialize(@id, @title, @description, @repository, @branch, @image, @port, @configured, @config_errors,
                     @manifest_error, @operation, @operation_error, @container, @matter, @pairing, @devices)
      end
    end

    getter record : BridgeRecord
    getter manifest : Manifest?
    getter manifest_error : String?
    getter operation : String? = nil
    getter operation_error : String? = nil
    getter container : ContainerStatus? = nil
    getter snapshot : DeviceModel::Snapshot? = nil
    getter matter_error : String? = nil
    getter matter_updated_at : Time? = nil
    getter pairing : Pairing? = nil
    getter link : MatterController::NodeLink

    @operations = Mutex.new
    @wake = Channel(Nil).new(1)
    @stopped = false
    @last_status : String? = nil
    # pairing codes the manager tried, so a failing code isn't retried every poll
    @tried_codes = {} of String => Time
    @commissioned_at : Time? = nil

    # set when the manager starts with different host settings, see ComposeOverride
    property? override_changed = false

    def initialize(@record : BridgeRecord, @manager : BridgeManager)
      @link = @manager.matter.link(@record.node_id.to_u64, peer)
      reload_manifest
    end

    def id : String
      @record.id
    end

    def manager : BridgeManager
      @manager
    end

    def directory : String
      File.join(BRIDGES_PATH, id)
    end

    def project : String
      "mm-#{id}"
    end

    def peer : Socket::IPAddress
      Socket::IPAddress.new(BRIDGE_HOST, @record.port)
    end

    def reload_manifest : Nil
      @manifest = Manifest.load(directory)
      @manifest_error = nil
    rescue error : Manifest::Invalid
      @manifest = nil
      @manifest_error = error.message
    end

    def manifest! : Manifest
      @manifest || raise Manifest::Invalid.new(@manifest_error || "#{Manifest::FILE} couldn't be read")
    end

    def record=(@record : BridgeRecord) : BridgeRecord
      @link.peer = peer
      @record
    end

    # -- status --

    def status : Status
      manifest = @manifest
      snapshot = @snapshot
      config_errors = manifest ? BridgeConfig.new(self).problems : [] of String
      Status.new(
        id: id,
        title: manifest.try(&.display_name) || id,
        description: manifest.try(&.description),
        repository: @record.repository,
        branch: @record.branch,
        image: manifest.try(&.image),
        port: @record.port,
        configured: config_errors.empty?,
        config_errors: config_errors,
        manifest_error: @manifest_error,
        operation: @operation,
        operation_error: @operation_error,
        container: @container,
        matter: MatterStatus.new(
          node_id: "0x#{@record.node_id.to_s(16)}",
          commissioned: @record.commissioned?,
          connected: @link.connected? && @matter_error.nil?,
          error: @matter_error,
          updated_at: @matter_updated_at,
          vendor_name: snapshot.try(&.vendor_name),
          product_name: snapshot.try(&.product_name),
          software_version: snapshot.try(&.software_version),
          admins: snapshot.try(&.admins) || [] of DeviceModel::Admin,
          pairing_window_open: snapshot.try(&.pairing_window_open?) || false,
        ),
        pairing: @pairing.try { |window| window.expired? ? nil : window },
        devices: DeviceCounts.new(snapshot.try(&.devices.size) || 0, snapshot.try(&.responding) || 0),
      )
    end

    def devices : Array(DeviceModel::Device)
      @snapshot.try(&.devices) || [] of DeviceModel::Device
    end

    def publish(force : Bool = false) : Nil
      json = status.to_json
      return if !force && json == @last_status
      @last_status = json
      @manager.hub.publish("bridge", JSON.parse(json))
    end

    # -- operations, run one at a time --

    # Runs an operation in the background, recording its progress in the status.
    # When `wait` is true it returns once the operation finishes.
    def perform(name : String, wait : Bool = false, &block : ->) : Nil
      done = Channel(Exception?).new(1)
      spawn(name: "#{id} #{name}") do
        @operations.synchronize do
          @operation = name
          @operation_error = nil
          publish
          begin
            block.call
            # report the container as it is now, not as it was before the operation
            refresh_container rescue nil
            done.send(nil)
          rescue error
            Log.warn(exception: error) { "#{id}: #{name} failed" }
            @operation_error = "#{name} failed: #{error.message}"
            done.send(error)
          ensure
            @operation = nil
            wake
            publish
          end
        end
      end
      if wait
        error = done.receive
        raise error if error
      end
    end

    def start(wait : Bool = false) : Nil
      perform("starting", wait) do
        prepare_storage
        compose(["up", "--detach", "--no-build", "--pull", "missing", "--remove-orphans"])
      end
    end

    def stop(wait : Bool = false) : Nil
      perform("stopping", wait) { compose(["stop"]) }
    end

    def restart(wait : Bool = false) : Nil
      # recreated rather than restarted, so changes to .env and the override apply
      perform("restarting", wait) do
        prepare_storage
        compose(["up", "--detach", "--no-build", "--pull", "missing", "--remove-orphans", "--force-recreate"])
      end
    end

    # Pulls the latest commit and image, then recreates the container if it's running
    def update(wait : Bool = false) : Nil
      perform("updating", wait) do
        branch = @record.branch
        Command.git(["fetch", "--depth", "1", "origin", branch || "HEAD"], chdir: directory).check!
        Command.git(["reset", "--hard", "FETCH_HEAD"], chdir: directory).check!
        reload_manifest
        manifest!
        @manager.write_env(self)
        compose(["pull"])
        if running?
          prepare_storage
          compose(["up", "--detach", "--no-build", "--remove-orphans"])
        end
      end
    end

    def running? : Bool
      @container.try(&.running?) || false
    end

    def compose(args : Array(String)) : Command::Result
      files = [manifest!.compose]
      files << override_path if File.exists?(override_path)
      Command.compose(directory, files, args).check!
    end

    # The manager's own compose layer for this bridge, see ComposeOverride
    def override_path : String
      File.join(STATE_PATH, "compose", "#{id}.yml")
    end

    # Writes the override for the current host settings, or removes it when
    # there's nothing to override. Returns true when it changed.
    def write_override : Bool
      content = begin
        manifest = manifest!
        compose_path = File.join(directory, manifest.compose)
        sets_logging = !File.exists?(compose_path) || ComposeOverride.sets_logging?(File.read(compose_path), manifest.service)
        ComposeOverride.content(manifest.service, id, ComposeOverride.driver,
          ComposeOverride.parse_options(ENV["BRIDGE_LOG_OPTIONS"]?), bridge_sets_logging: sets_logging)
      rescue error : ArgumentError
        Log.error { "#{id}: #{error.message}, leaving its logging settings alone" }
        nil
      end
      existing = File.exists?(override_path) ? File.read(override_path) : nil
      return false if existing == content

      if content
        Dir.mkdir_p(File.dirname(override_path))
        File.write(override_path, content)
      else
        File.delete?(override_path)
      end
      true
    end

    private def prepare_storage : Nil
      @manager.write_env(self)
      write_override
      # this start applies it
      self.override_changed = false
      manifest!.storage.try { |storage| Dir.mkdir_p(File.join(directory, storage)) }
      if (config = manifest!.config) && !File.exists?(File.join(directory, config.file))
        raise "#{config.file} hasn't been written, configure the bridge first"
      end
    end

    # -- Matter --

    # Commissions the bridge onto the manager's fabric with a pairing code, then
    # opens a pairing window for a home controller
    def commission(code : String, open_window : Bool = true) : Nil
      @link.disconnect
      @manager.matter.commission(@record.node_id.to_u64, code, peer)
      BridgeRecord.mark_commissioned(id, true)
      self.record = BridgeRecord.find?(id) || @record
      @commissioned_at = Time.utc
      @matter_error = nil
      refresh_matter
      open_pairing_window if open_window
    ensure
      publish
    end

    def open_pairing_window : Pairing
      # a bridge has one window at a time, a new one replaces any that's open
      window = begin
        @link.open_pairing_window(PAIRING_WINDOW)
      rescue error : Matter::Error
        Log.debug { "#{id}: replacing the open pairing window (#{error.message})" }
        @link.close_pairing_window
        @link.open_pairing_window(PAIRING_WINDOW)
      end
      snapshot = @snapshot
      vendor = snapshot.try(&.vendor_id).try(&.to_u16) || 0xFFF1_u16
      product = snapshot.try(&.product_id).try(&.to_u16) || 0x8000_u16
      payload = Matter::SetupPayload::QRCode.generate_qr_code(window.discriminator, window.pin, vendor, product,
        capabilities: Matter::SetupPayload::QRCode::DiscoveryCapability::OnNetwork)
      svg = QRCode.new(payload, level: :m).as_svg
      pairing = Pairing.new(window.manual_pairing_code, payload, svg, Time.utc + PAIRING_WINDOW.seconds)
      @pairing = pairing
      # the snapshot from before the window opened would close it again on the next poll
      refresh_matter
      Log.info { "#{id}: pairing window open until #{pairing.expires_at}" }
      wake
      publish
      pairing
    end

    def close_pairing_window : Nil
      @link.close_pairing_window
      @pairing = nil
      wake
      publish
    end

    # -- supervision --

    def wake : Nil
      select
      when @wake.send(nil)
      else
      end
    end

    def stop_supervising : Nil
      @stopped = true
      wake
    end

    # Polls the container and the Matter node until the bridge is removed
    def supervise : Nil
      until @stopped
        begin
          poll
        rescue error
          Log.warn(exception: error) { "#{id}: status poll failed" }
        end
        publish
        select
        when @wake.receive
        when timeout(POLL_INTERVAL)
        end
      end
    ensure
      @link.disconnect
    end

    def poll : Nil
      refresh_container
      # a container left "created" failed to start, likely with the previous settings
      if override_changed? && (running? || @container.try(&.state) == "created")
        self.override_changed = false
        Log.info { "#{id}: recreating the container for the new logging settings" }
        restart
      end
      unless running?
        @link.disconnect
        @matter_error = nil
        return
      end

      if @record.commissioned?
        refresh_matter
        recommission_from_logs if @matter_error
      else
        recommission_from_logs
      end
      @pairing = nil if @pairing.try(&.expired?) || (@snapshot && !@snapshot.try(&.pairing_window_open?))
    end

    def refresh_container : Nil
      service = @manifest.try(&.service)
      summary = @manager.docker.project_containers(project).find { |entry| service.nil? || entry.labels["com.docker.compose.service"]? == service }
      unless summary
        @container = nil
        return
      end
      details = @manager.docker.inspect?(summary.id)
      @container = ContainerStatus.new(
        id: summary.id[0, 12],
        name: summary.name,
        image: summary.image,
        state: details.try(&.state.status) || summary.state,
        running: details.try(&.state.running?) || summary.state == "running",
        restart_count: details.try(&.restart_count) || 0,
        started_at: details.try(&.state.started_at),
        health: details.try(&.state.health).try(&.["Status"]?).try(&.as_s?),
        error: details.try(&.state.error).presence,
        tty: details.try(&.config.tty?) || false,
      )
    rescue error : Docker::Error
      @container = nil
      @operation_error ||= error.message
    end

    def refresh_matter : Nil
      values = DeviceModel.status_reads.flat_map { |paths| @link.read(paths, fabric_filtered: false) }
      @snapshot = DeviceModel.snapshot(values, @manager.matter.fabric)
      @matter_updated_at = Time.utc
      @matter_error = nil
    rescue error : Matter::Error | IO::Error | Socket::Error
      @matter_error = "can't reach the bridge over Matter: #{error.message}"
    end

    # A bridge prints its pairing code while it isn't commissioned. If one appears
    # in the output of the running container, the bridge was reset or was never
    # commissioned, so the manager commissions it.
    private def recommission_from_logs : Nil
      code = pairing_code_from_logs
      unless code
        unless @record.commissioned?
          @matter_error = "The bridge is already paired with another controller. Open a pairing window in that app and enter its code to add the manager."
        end
        return
      end
      if (tried = @tried_codes[code]?) && Time.utc - tried < 5.minutes
        return
      end
      @tried_codes[code] = Time.utc
      Log.info { "#{id}: commissioning with the pairing code from its output" }
      commission(code)
    rescue error : Matter::Error | IO::Error | Socket::Error
      @matter_error = "Couldn't commission the bridge: #{error.message}"
    end

    def pairing_code_from_logs : String?
      container = @container || return
      # a code printed before the manager last commissioned the bridge is used up
      since = [container.started_time.try(&.-(1.second)), @commissioned_at].compact.max?
      lines = @manager.docker.logs(container.id, tail: 400, since: since, tty: container.tty?)
      lines.reverse_each do |line|
        if match = PAIRING_CODE_LINE.match(line.text)
          return match[1].delete('-')
        end
      end
      nil
    end
  end
end
