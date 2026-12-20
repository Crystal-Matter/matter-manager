require "action-controller/logger"
require "socket"

module App
  NAME = "matter-manager"
  {% begin %}
    VERSION = {{ `shards version "#{__DIR__}"`.chomp.stringify.downcase }}
  {% end %}

  Log         = ::Log.for(NAME)
  LOG_BACKEND = ActionController.default_backend

  # Every address on the server: `::` takes IPv6 and IPv4 connections on Linux,
  # `0.0.0.0` only IPv4, for hosts with IPv6 turned off
  def self.any_address : String
    TCPServer.new("::", 0).close
    "::"
  rescue Socket::Error
    "0.0.0.0"
  end

  ENVIRONMENT   = ENV["SG_ENV"]? || "development"
  IS_PRODUCTION = ENVIRONMENT == "production"

  DEFAULT_PORT         = (ENV["SG_SERVER_PORT"]? || 8540).to_i
  DEFAULT_HOST         = ENV["SG_SERVER_HOST"]?.presence || App.any_address
  DEFAULT_THREAD_COUNT = (ENV["SG_WORKER_COUNT"]? || 1).to_i

  STATIC_FILE_PATH = ENV["PUBLIC_WWW_PATH"]? || "./www"

  # MCP (Model Context Protocol) endpoint, set to an empty string to disable it
  MCP_PATH = ENV["SG_MCP_PATH"]? || "/mcp"

  # MCP Apps cards, HTML files rendered by MCP clients for tool results
  MCP_UI_PATH = ENV["SG_MCP_UI"]? || "./cards"

  # MCP Apps card previewer, development builds only. An empty string disables it
  MCP_PREVIEW_PATH = ENV["SG_MCP_PREVIEW_PATH"]? || "/mcp/card/preview"

  # Guides served to MCP clients and the UI, such as the bridge development guide
  DOCS_PATH = ENV["MANAGER_DOCS_PATH"]? || "./docs"

  # Everything the manager keeps: its database, Matter fabric and the bridge checkouts.
  # Bridge compose files bind mount paths below it, so in Docker it must be mounted at
  # the same path inside the container as on the host.
  MANAGER_HOME = File.expand_path(ENV["MANAGER_HOME"]? || "./data")
  BRIDGES_PATH = File.join(MANAGER_HOME, "bridges")
  STATE_PATH   = File.join(MANAGER_HOME, "manager")
  BACKUPS_PATH = File.join(MANAGER_HOME, "backups")
  # where an uploaded backup waits for the manager to restart
  RESTORE_PATH = File.join(MANAGER_HOME, ".restore")

  # The manager's own docker-compose.yml and .env, mounted read only so backups
  # include them
  INSTALL_PATH = ENV["INSTALL_PATH"]? || "/install"
  ZIP_BIN      = ENV["ZIP_BIN"]? || "zip"
  UNZIP_BIN    = ENV["UNZIP_BIN"]? || "unzip"
  TAR_BIN      = ENV["TAR_BIN"]? || "tar"

  DOCKER_SOCKET = ENV["DOCKER_SOCKET"]? || "/var/run/docker.sock"
  DOCKER_BIN    = ENV["DOCKER_BIN"]? || "docker"
  GIT_BIN       = ENV["GIT_BIN"]? || "git"

  # The user and group the bridge containers run as, written to each bridge's `.env`
  BRIDGE_UID = ENV["MATTER_UID"]? || "1000"
  BRIDGE_GID = ENV["MATTER_GID"]? || "1000"

  # The first Matter port handed to a bridge, later bridges take the next free port
  FIRST_MATTER_PORT = (ENV["FIRST_MATTER_PORT"]? || 5540).to_i

  # How often bridges are polled over Matter for their status
  POLL_INTERVAL = (ENV["MATTER_POLL_INTERVAL"]? || 15).to_i.seconds

  # How often bridges are checked for newer images and commits
  UPDATE_CHECK_INTERVAL = (ENV["UPDATE_CHECK_INTERVAL"]? || 360).to_i.minutes

  # The address bridges are reached at over Matter, they share the host network
  BRIDGE_HOST = ENV["BRIDGE_HOST"]? || "127.0.0.1"

  # The URL users open the manager at, OAuth redirects are built from it.
  # When unset they're built from the request's Host header
  PUBLIC_URL = ENV["PUBLIC_URL"]?.presence.try(&.rchop('/'))

  # Reverse proxies whose X-Forwarded-For, X-Forwarded-Host and X-Real-IP headers
  # are believed: addresses or CIDR ranges. Only a proxy on the server itself by
  # default, the headers are ignored from every other address
  TRUSTED_PROXIES = ENV["TRUSTED_PROXIES"]?.presence || "127.0.0.1, ::1"

  # How long a browser stays signed in
  SESSION_LIFETIME = (ENV["SESSION_DAYS"]?.presence || "30").to_i.clamp(1, 365).days

  # Signing in with the server's own user accounts, on unless set to false
  LOCAL_SIGN_IN = ENV["LOCAL_SIGN_IN"]? != "false"

  # Where the host's passwd, shadow and group files are, its /etc mounted read only
  LOCAL_ACCOUNTS_PATH = ENV["LOCAL_ACCOUNTS_PATH"]?.presence || "/etc"

  # Only members of this group on the host can sign in, when set
  LOCAL_SIGN_IN_GROUP = ENV["LOCAL_SIGN_IN_GROUP"]?.presence

  # Allows signing in without an OAuth provider, for development and tests only
  DEVELOPER_SIGN_IN = ENV["DEVELOPER_SIGN_IN"]? == "true"

  COOKIE_SESSION_KEY = ENV["COOKIE_SESSION_KEY"]? || "_matter_manager_"

  def self.running_in_production?
    IS_PRODUCTION
  end

  # flag to indicate if we're outputting trace logs
  class_getter? trace : Bool = false

  # Registers callbacks for USR1 signal
  #
  # **`USR1`**
  # toggles the application logs (`NAME.*`) between `:trace` and their default level,
  # `:info` in production and `:debug` otherwise.
  # Other log sources, such as `action-controller.*`, are not changed.
  def self.register_severity_switch_signals : Nil
    {% unless flag?(:win32) %}
      Signal::USR1.trap do |signal|
        @@trace = !@@trace
        level = @@trace ? ::Log::Severity::Trace : (running_in_production? ? ::Log::Severity::Info : ::Log::Severity::Debug)
        puts " > Log level changed to #{level}"
        ::Log.builder.bind "#{NAME}.*", level, LOG_BACKEND

        # Ignore standard behaviour of the signal
        signal.ignore

        # we need to re-register our interest in the signal
        register_severity_switch_signals
      end
    {% end %}
  end
end
