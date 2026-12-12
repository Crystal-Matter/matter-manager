# Matter bridges: containers that expose devices (air conditioners, plugs, ...) to
# Matter home controllers such as Apple Home. Install a bridge from a git
# repository, configure it, start it and pair it with a home controller.
class App::Bridges < App::Authenticated
  base "/api/bridges"

  getter bridges : BridgeManager { BridgeManager.instance }

  # every installed bridge and its status: container state, Matter connection,
  # admins (paired home controllers), open pairing window and how many devices respond
  @[AC::MCP(ui: "bridges/status.html")]
  @[AC::Route::GET("/")]
  def index : Array(Bridge::Status)
    bridges.all.map(&.status)
  end

  # a bridge's status
  @[AC::MCP(ui: "bridges/status.html")]
  @[AC::Route::GET("/:id")]
  def show(
    @[AC::Param::Info(description: "the bridge's ID, its manifest name", example: "daikin_ac-matter")]
    id : String,
  ) : Bridge::Status
    bridges.find(id).status
  end

  struct Installation
    include JSON::Serializable

    # a git URL, or owner/repo for GitHub
    getter repository : String
    # the branch or tag to install, defaults to the repository's default branch
    getter branch : String? = nil

    def initialize(@repository, @branch = nil)
    end
  end

  # installs a bridge from a git repository that has a matter-bridge.yml manifest.
  # The repository is cloned and given a Matter port and a configuration copied from
  # its example. Configure it, then start it.
  @[AC::Route::POST("/", body: :installation, status_code: HTTP::Status::CREATED)]
  def create(installation : Installation) : Bridge::Status
    require_admin!
    bridges.install(installation.repository, installation.branch).status
  end

  # removes a bridge: leaves its Matter fabric, removes its container and deletes its
  # checkout and configuration. Home controllers it was paired with show it as not
  # responding until it's removed from them.
  @[AC::Route::DELETE("/:id", status_code: HTTP::Status::NO_CONTENT)]
  def destroy(id : String) : Nil
    require_admin!
    bridges.uninstall(id)
  end

  # starts the bridge's container, pulling its image if it isn't on the host yet.
  # Returns straight away unless wait is true, the status shows progress.
  @[AC::Route::POST("/:id/start")]
  def start(id : String, wait : Bool = false) : Bridge::Status
    require_admin!
    bridge = bridges.find(id)
    bridge.start(wait)
    bridge.status
  end

  # stops the bridge's container
  @[AC::Route::POST("/:id/stop")]
  def stop(id : String, wait : Bool = false) : Bridge::Status
    require_admin!
    bridge = bridges.find(id)
    bridge.stop(wait)
    bridge.status
  end

  # restarts the bridge's container, so it reads its configuration again
  @[AC::Route::POST("/:id/restart")]
  def restart(id : String, wait : Bool = false) : Bridge::Status
    require_admin!
    bridge = bridges.find(id)
    bridge.restart(wait)
    bridge.status
  end

  # updates the bridge: pulls the latest commit of its repository and its latest
  # image, recreates the container if it's running and removes the image it
  # replaced. Returns straight away unless wait is true, the status's progress
  # shows each step and the download.
  @[AC::Route::POST("/:id/update")]
  def update(id : String, wait : Bool = false) : Bridge::Status
    require_admin!
    bridge = bridges.find(id)
    bridge.update(wait)
    bridge.status
  end

  # checks the bridge for a newer image or new commits now. update shows the result
  # in the bridge's status too.
  @[AC::MCP(behaviour: :idempotent)]
  @[AC::Route::POST("/:id/check_update")]
  def check_update(id : String) : UpdateStatus
    bridges.find(id).check_update
  end

  # checks the container and Matter node now rather than waiting for the next poll
  @[AC::MCP(behaviour: :idempotent)]
  @[AC::Route::POST("/:id/refresh")]
  def refresh(id : String) : Bridge::Status
    bridge = bridges.find(id)
    bridge.poll
    bridge.publish
    bridge.status
  end

  struct PortChange
    include JSON::Serializable
    getter port : Int32

    def initialize(@port)
    end
  end

  # changes the UDP port the bridge's Matter server listens on, restarting it
  @[AC::Route::PUT("/:id/port", body: :change)]
  def port(id : String, change : PortChange) : Bridge::Status
    require_admin!
    bridges.change_port(id, change.port).status
  end

  # the bridge's settings: its configuration file (as YAML and as JSON values), the
  # JSON Schema the values must match and its environment settings. Secrets are
  # masked for viewers.
  @[AC::Route::GET("/:id/config")]
  def config(id : String) : BridgeConfig::Document
    BridgeConfig.new(bridges.find(id)).document(reveal: current_user!.admin?)
  end

  # changes the bridge's settings. Send `yaml` to replace the configuration file's
  # text, or `values` to replace its content, and `env` to change environment
  # settings. Invalid settings are rejected with the problems found. Restart the
  # bridge for it to read them.
  @[AC::Route::PUT("/:id/config", body: :change)]
  def update_config(id : String, change : BridgeConfig::Change, restart : Bool = false) : BridgeConfig::Document
    require_admin!
    bridge = bridges.find(id)
    config = BridgeConfig.new(bridge)
    config.apply(change)
    bridge.restart if restart && bridge.running?
    bridge.publish
    config.document(reveal: true)
  end

  struct Validation
    include JSON::Serializable
    getter? valid : Bool
    getter problems : Array(String)

    def initialize(@valid, @problems)
    end
  end

  struct ConfigText
    include JSON::Serializable
    getter yaml : String

    def initialize(@yaml)
    end
  end

  # checks a configuration file's text against the bridge's schema without saving it
  @[AC::MCP(behaviour: :read_only)]
  @[AC::Route::POST("/:id/config/validate", body: :config)]
  def validate_config(id : String, config : ConfigText) : Validation
    problems = BridgeConfig.new(bridges.find(id)).validate(config.yaml)
    Validation.new(problems.empty?, problems)
  end

  # the container's recent output, oldest first. `search` keeps lines containing it
  # (case insensitive), `since` is a unix time
  @[AC::Route::GET("/:id/logs")]
  def logs(id : String, tail : Int32 = 200, since : Int64? = nil, search : String? = nil) : Array(Docker::LogLine)
    bridge = bridges.find(id)
    container = bridge.container || bridge.tap(&.refresh_container).container
    return [] of Docker::LogLine unless container
    lines = bridges.docker.logs(container.id, tail: tail.clamp(1, 5000), since: since.try { |time| Time.unix(time) }, tty: container.tty?)
    if term = search.presence
      lines.select!(&.text.downcase.includes?(term.downcase))
    end
    lines
  end

  struct PairingCode
    include JSON::Serializable
    # an 11 digit manual pairing code, dashes allowed
    getter code : String

    def initialize(@code)
    end
  end

  # adds the manager as an admin of a bridge using a pairing code. Only needed when
  # the bridge was paired with another controller before the manager could pair it:
  # open a pairing window in that controller's app and enter its code. The manager
  # pairs new bridges by itself.
  @[AC::Route::POST("/:id/commission", body: :pairing)]
  def commission(id : String, pairing : PairingCode) : Bridge::Status
    require_admin!
    bridge = bridges.find(id)
    code = pairing.code.delete("- ")
    raise ArgumentError.new("a manual pairing code has 11 digits") unless code.matches?(/\A\d{11}\z/)
    bridge.commission(code, open_window: false)
    bridge.status
  end

  # opens a 15 minute pairing window, so a home controller such as Apple Home, Google
  # Home or Alexa can add the bridge. Returns the QR code and manual pairing code to
  # enter in the controller's app.
  @[AC::MCP(ui: "bridges/pairing.html")]
  @[AC::Route::POST("/:id/pairing_window")]
  def open_pairing_window(id : String) : Bridge::Pairing
    require_admin!
    bridges.find(id).open_pairing_window
  end

  # closes the bridge's pairing window
  @[AC::Route::DELETE("/:id/pairing_window", status_code: HTTP::Status::NO_CONTENT)]
  def close_pairing_window(id : String) : Nil
    require_admin!
    bridges.find(id).close_pairing_window
  end

  struct AttributeRead
    include JSON::Serializable

    # leave out for every endpoint
    getter endpoint : UInt16? = nil
    # leave out for every cluster
    getter cluster : UInt32? = nil
    # leave out for every attribute
    getter attribute : UInt32? = nil

    def initialize(@endpoint = nil, @cluster = nil, @attribute = nil)
    end
  end

  # reads attributes from the bridge over Matter, for testing a bridge. IDs are
  # decimal, i.e. cluster 513 (0x0201) is Thermostat. Structures are keyed by their
  # field's context tag and byte strings are hex.
  @[AC::MCP(behaviour: :read_only)]
  @[AC::Route::POST("/:id/matter/read", body: :read)]
  def matter_read(id : String, read : AttributeRead) : Array(MatterController::AttributeValue)
    path = Matter::InteractionModel::AttributePath.new(endpoint: read.endpoint, cluster: read.cluster, attribute: read.attribute)
    bridges.find(id).link.read([path], fabric_filtered: false)
  end

  struct CommandInvoke
    include JSON::Serializable

    getter endpoint : UInt16
    getter cluster : UInt32
    getter command : UInt32
    # the command's fields as hex encoded Matter TLV, leave out for commands without fields
    getter fields : String? = nil
    getter? timed : Bool = false

    def initialize(@endpoint, @cluster, @command, @fields = nil, @timed = false)
    end
  end

  # invokes any Matter command on the bridge, for testing a bridge. Returns the
  # command's response fields, if it has any
  @[AC::Route::POST("/:id/matter/invoke", body: :invoke)]
  def matter_invoke(id : String, invoke : CommandInvoke) : JSON::Any?
    require_admin!
    fields = invoke.fields.try(&.hexbytes) || Bytes.empty
    bridges.find(id).link.invoke(invoke.endpoint, invoke.cluster, invoke.command, fields, invoke.timed?)
  end
end
