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

  # The client's address. ActionController's version cuts the connection's
  # address at the first colon, which leaves "[" of an IPv6 address. Proxy
  # headers come first, as there.
  def client_ip : String
    @client_address ||= begin
      forwarded = request.headers["X-Forwarded-For"]? || request.headers["X-Real-IP"]?
      forwarded.try(&.split(',').first.strip.presence) || App::Base.connection_address(request.remote_address)
    end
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

  # the signed in user, from the session cookie or a bearer token
  getter current_user : User? do
    if token = bearer_token
      ApiToken.authenticate(token)
    elsif id = session["user_id"]?.as?(Int64)
      User.find?(id)
    end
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

  # raises unless the user can make changes
  def require_admin! : User
    user = current_user!
    raise Forbidden.new("only admins can make changes, ask an admin to change your role") unless user.admin?
    user
  end

  # -- error responses --

  struct ErrorResponse
    include JSON::Serializable

    getter error : String
    getter problems : Array(String)?

    def initialize(@error, @problems = nil)
    end
  end

  @[AC::Route::Exception(Unauthorized, status_code: HTTP::Status::UNAUTHORIZED)]
  def unauthorized(error) : ErrorResponse
    ErrorResponse.new(error.message || "sign in required")
  end

  @[AC::Route::Exception(Forbidden, status_code: HTTP::Status::FORBIDDEN)]
  def forbidden(error) : ErrorResponse
    ErrorResponse.new(error.message || "forbidden")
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

# Controllers whose every route needs a signed in user
abstract class App::Authenticated < App::Base
  @[AC::Route::Filter(:before_action)]
  def authenticate
    current_user!
  end
end
