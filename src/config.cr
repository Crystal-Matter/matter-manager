# Application dependencies
require "action-controller"
require "./constants"

# Application code
require "./models/*"
require "./services/matter_ids"
require "./services/*"
require "./controllers/application"
require "./controllers/*"

# Server required after application controllers
require "action-controller/server"

# Exposes the application routes to LLM clients
require "action-controller/mcp"

module App
  # Configure logging (backend defined in constants.cr)
  log_level = ::Log::Severity.parse?(ENV["LOG_LEVEL"]? || "") ||
              (running_in_production? ? ::Log::Severity::Info : ::Log::Severity::Debug)
  ::Log.setup "*", :warn, LOG_BACKEND
  ::Log.builder.bind "action-controller.*", ::Log::Severity::Info, LOG_BACKEND
  ::Log.builder.bind "#{NAME}.*", log_level, LOG_BACKEND

  # Filter out sensitive params that shouldn't be logged
  filter_params = ["password", "bearer_token", "code", "state", "secret"]
  keeps_headers = ["X-Request-ID"]

  # Headers that tell browsers to keep other sites away from the web app
  class SecurityHeaders
    include HTTP::Handler

    # the web app loads its own scripts and styles only. Svelte sets inline
    # styles, and people's pictures come from their sign in provider
    POLICY = [
      "default-src 'self'",
      "img-src 'self' data: https:",
      "style-src 'self' 'unsafe-inline'",
      "connect-src 'self'",
      "object-src 'none'",
      "base-uri 'self'",
      "form-action 'self'",
      "frame-ancestors 'none'",
    ].join("; ")

    HTTPS = PUBLIC_URL.try(&.starts_with?("https://")) || false

    def call(context : HTTP::Server::Context)
      headers = context.response.headers
      headers["X-Content-Type-Options"] = "nosniff"
      headers["X-Frame-Options"] = "DENY"
      headers["Referrer-Policy"] = "same-origin"
      headers["Cross-Origin-Opener-Policy"] = "same-origin"
      headers["Strict-Transport-Security"] = "max-age=31536000" if HTTPS
      # the card previewer of development builds runs inline scripts
      preview = !MCP_PREVIEW_PATH.empty? && context.request.path.starts_with?(MCP_PREVIEW_PATH)
      headers["Content-Security-Policy"] = POLICY unless preview
      call_next(context)
    end
  end

  # Add handlers that should run before your application
  ActionController::Server.before(
    SecurityHeaders.new,
    ActionController::ErrorHandler.new(running_in_production?, keeps_headers),
    ActionController::LogHandler.new(filter_params),
    HTTP::CompressHandler.new
  )

  # The web app, built from frontend/ into www/
  if File.directory?(STATIC_FILE_PATH)
    ActionController::Server.before(
      ::HTTP::StaticFileHandler.new(STATIC_FILE_PATH, directory_listing: false)
    )
  end

  # MCP instructions, sent to clients when they connect
  def self.mcp_instructions : String
    path = File.join(DOCS_PATH, "mcp-instructions.md")
    File.exists?(path) ? File.read(path) : "Manages Matter bridge containers."
  end

  # Tools are generated from the routes, their descriptions from code comments
  ActionController::MCPServer.tap do |mcp|
    mcp.server_name = NAME
    mcp.server_version = VERSION
    mcp.description_path = ENV["SG_MCP_DESCRIPTION"]? || "mcp.yml"
    mcp.instructions = "#{mcp_instructions}\n\n#{mcp.toolbox_instructions}"

    # MCP Apps cards: bridge and device status
    mcp.ui_base = MCP_UI_PATH if File.directory?(MCP_UI_PATH)
    mcp.ui_meta = ActionController::MCPServer::UIMeta.new(prefers_border: true)

    # MCP clients authenticate with a personal access token, created in the web app
    mcp.auth_probe = "/api/users/access"
  end

  # The session secret is generated on first start unless one is configured
  def self.session_secret : String
    if secret = ENV["COOKIE_SESSION_SECRET"]?.presence
      return secret
    end
    path = File.join(STATE_PATH, "session.secret")
    return File.read(path).strip if File.exists?(path)
    Dir.mkdir_p(STATE_PATH)
    secret = Random::Secure.hex(32)
    File.write(path, secret, perm: 0o600)
    secret
  end

  if DEVELOPER_SIGN_IN
    Log.warn { "DEVELOPER_SIGN_IN is on: anyone who can reach the manager can sign in as anyone, with just a name. Turn it off before others can reach it" }
  end

  ActionController::Session.configure do |settings|
    settings.key = COOKIE_SESSION_KEY
    settings.secret = session_secret
    settings.max_age = SESSION_LIFETIME.total_seconds.to_i
    # the manager is usually opened over plain HTTP on the local network
    settings.secure = PUBLIC_URL.try(&.starts_with?("https://")) || false
  end
end
