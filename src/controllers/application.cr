require "uuid"
require "yaml"

abstract class App::Base < ActionController::Base
  Log = ::App::Log.for("controller")

  class Unauthorized < Exception
  end

  class Forbidden < Exception
  end

  class TooManyRequests < Exception
  end

  # the password or provider checked out, now the code from their authenticator app
  class TwoFactorRequired < Exception
  end

  # The client's address. ActionController's version cuts the connection's
  # address at the first colon, which leaves "[" of an IPv6 address, and believes
  # proxy headers from anyone. Here they only count from a trusted proxy.
  def client_ip : String
    @client_address ||= TrustedProxies.client_address(
      App::Base.connection_address(request.remote_address),
      request.headers["X-Forwarded-For"]?,
      request.headers["X-Real-IP"]?,
    )
  end

  # An address IPv4 clients reach a server listening on `::` by is given as IPv4
  def self.connection_address(address : Socket::Address?) : String
    return "127.0.0.1" unless ip = address.as?(Socket::IPAddress)
    mapped = ip.address.lchop("::ffff:")
    mapped.count('.') == 3 ? mapped : ip.address
  end

  @client_address : String?

  # This makes it simple to match client requests with server side logs.
  @[AC::Route::Filter(:before_action)]
  def set_request_id
    request_id = UUID.random.to_s
    Log.context.set(client_ip: client_ip, request_id: request_id)
    response.headers["X-Request-ID"] = request_id
  end

  # Browsers send the session cookie with requests other sites make, so changes
  # and WebSockets that come with a cookie must come from the web app itself.
  # Browsers say where a request comes from in Origin, and scripts can't change it.
  @[AC::Route::Filter(:before_action)]
  def check_origin
    return if bearer_token
    origin = request.headers["Origin"]? || return
    return if {"GET", "HEAD", "OPTIONS"}.includes?(request.method) && !request.headers["Upgrade"]?
    return if same_origin?(origin)
    Log.warn { "refused a #{request.method} #{request.path} from #{origin.inspect}" }
    raise Forbidden.new("requests from other sites aren't accepted")
  end

  private def same_origin?(origin : String) : Bool
    origin = origin.downcase.rchop('/')
    return true if PUBLIC_URL.try(&.downcase.==(origin))
    _scheme, separator, authority = origin.partition("://")
    return false if separator.empty? || authority.empty?
    hosts = [request.headers["Host"]?]
    if TrustedProxies.trusted?(App::Base.connection_address(request.remote_address))
      hosts << request.headers["X-Forwarded-Host"]?.try(&.split(',').first.strip)
    end
    hosts.compact.any? { |host| host.downcase == authority }
  end

  # the signed in user, from the session cookie or a bearer token
  getter current_user : User? do
    if token = bearer_token
      ApiToken.authenticate(token)
    else
      session_user
    end
  end

  # Sessions end after SESSION_LIFETIME, and when the person signs out anywhere
  private def session_user : User?
    id = session["user_id"]?.as?(Int64) || return
    signed_in = session["signed_in_at"]?.as?(Int64) || return
    return if Time.utc.to_unix - signed_in > SESSION_LIFETIME.total_seconds
    return if signed_in < User.sessions_valid_from(id)
    User.find?(id)
  end

  def start_session(user : User) : User
    session.clear
    session["user_id"] = user.id
    session["signed_in_at"] = Time.utc.to_unix
    user
  end

  private def bearer_token : String?
    header = request.headers["Authorization"]?
    return unless header
    scheme, _, token = header.partition(' ')
    scheme.compare("bearer", case_insensitive: true).zero? ? token.strip.presence : nil
  end

  def current_user! : User
    current_user || raise Unauthorized.new("sign in to use the manager")
  end

  # raises until an admin has let the person in
  def require_access! : User
    user = current_user!
    raise Forbidden.new("an admin needs to approve your account before you can use the manager") if user.role.pending?
    user
  end

  # raises unless the user can make changes
  def require_admin! : User
    user = require_access!
    raise Forbidden.new("only admins can make changes, ask an admin to change your role") unless user.admin?
    user
  end

  # -- error responses --

  struct ErrorResponse
    include JSON::Serializable

    getter error : String
    getter problems : Array(String)?
    # true when signing in needs the code from the person's authenticator app
    getter two_factor : Bool?

    def initialize(@error, @problems = nil, @two_factor = nil)
    end
  end

  @[AC::Route::Exception(TwoFactorRequired, status_code: HTTP::Status::UNAUTHORIZED)]
  def two_factor_required(error) : ErrorResponse
    ErrorResponse.new(error.message || "enter the code from your authenticator app", two_factor: true)
  end

  @[AC::Route::Exception(Unauthorized, status_code: HTTP::Status::UNAUTHORIZED)]
  def unauthorized(error) : ErrorResponse
    ErrorResponse.new(error.message || "sign in required")
  end

  @[AC::Route::Exception(Forbidden, status_code: HTTP::Status::FORBIDDEN)]
  def forbidden(error) : ErrorResponse
    ErrorResponse.new(error.message || "forbidden")
  end

  @[AC::Route::Exception(AC::Route::PayloadTooLarge, status_code: HTTP::Status::PAYLOAD_TOO_LARGE)]
  def payload_too_large(error) : ErrorResponse
    ErrorResponse.new(error.message || "the request is too large")
  end

  @[AC::Route::Exception(TooManyRequests, status_code: HTTP::Status::TOO_MANY_REQUESTS)]
  def too_many_requests(error) : ErrorResponse
    ErrorResponse.new(error.message || "too many attempts")
  end

  @[AC::Route::Exception(App::BridgeManager::NotFound, status_code: HTTP::Status::NOT_FOUND)]
  def not_found(error) : ErrorResponse
    ErrorResponse.new(error.message || "not found")
  end

  @[AC::Route::Exception(App::BridgeManager::Conflict, status_code: HTTP::Status::CONFLICT)]
  @[AC::Route::Exception(App::ManagerUpdate::Unavailable, status_code: HTTP::Status::CONFLICT)]
  def conflict(error) : ErrorResponse
    ErrorResponse.new(error.message || "conflict")
  end

  @[AC::Route::Exception(App::BridgeConfig::Invalid, status_code: HTTP::Status::UNPROCESSABLE_ENTITY)]
  def invalid_config(error) : ErrorResponse
    ErrorResponse.new("the configuration isn't valid", error.problems)
  end

  @[AC::Route::Exception(App::Manifest::Invalid, status_code: HTTP::Status::UNPROCESSABLE_ENTITY)]
  @[AC::Route::Exception(App::DeviceCommand::Invalid, status_code: HTTP::Status::UNPROCESSABLE_ENTITY)]
  @[AC::Route::Exception(App::DeviceLayout::Invalid, status_code: HTTP::Status::UNPROCESSABLE_ENTITY)]
  @[AC::Route::Exception(ArgumentError, status_code: HTTP::Status::BAD_REQUEST)]
  def invalid(error) : ErrorResponse
    ErrorResponse.new(error.message || "invalid request")
  end

  @[AC::Route::Exception(App::Command::Failed, status_code: HTTP::Status::BAD_GATEWAY)]
  @[AC::Route::Exception(App::Docker::Error, status_code: HTTP::Status::BAD_GATEWAY)]
  @[AC::Route::Exception(Matter::Error, status_code: HTTP::Status::BAD_GATEWAY)]
  def upstream(error) : ErrorResponse
    ErrorResponse.new(error.message || "the operation failed")
  end

  # covers no acceptable response format and not an acceptable post format
  @[AC::Route::Exception(AC::Route::NotAcceptable, status_code: HTTP::Status::NOT_ACCEPTABLE)]
  @[AC::Route::Exception(AC::Route::UnsupportedMediaType, status_code: HTTP::Status::UNSUPPORTED_MEDIA_TYPE)]
  def bad_media_type(error) : AC::Error::ContentResponse
    AC::Error::ContentResponse.new error: error.message.as(String), accepts: error.accepts
  end

  # handles paramater missing or a bad paramater value / format
  @[AC::Route::Exception(AC::Route::Param::MissingError, status_code: HTTP::Status::UNPROCESSABLE_ENTITY)]
  @[AC::Route::Exception(AC::Route::Param::ValueError, status_code: HTTP::Status::BAD_REQUEST)]
  def invalid_param(error) : AC::Error::ParameterResponse
    AC::Error::ParameterResponse.new error: error.message.as(String), parameter: error.parameter, restriction: error.restriction
  end
end

# Controllers whose every route needs a signed in user an admin has let in
abstract class App::Authenticated < App::Base
  @[AC::Route::Filter(:before_action)]
  def authenticate
    require_access!
  end
end
