# Personal access tokens, for MCP clients and scripts. A token acts as the person
# who created it.
@[AC::MCP(hide: true)]
class App::Tokens < App::Authenticated
  base "/api/tokens"

  # the signed in user's tokens
  @[AC::Route::GET("/")]
  def index : Array(ApiToken)
    ApiToken.for_user(current_user!.id)
  end

  struct NewToken
    include JSON::Serializable
    getter name : String

    def initialize(@name)
    end
  end

  struct CreatedToken
    include JSON::Serializable
    getter token : ApiToken
    # only shown now, store it somewhere safe
    getter secret : String

    def initialize(@token, @secret)
    end
  end

  # creates a token
  @[AC::Route::POST("/", body: :details, status_code: HTTP::Status::CREATED)]
  def create(details : NewToken) : CreatedToken
    raise Forbidden.new("tokens can't create tokens") if request.headers["Authorization"]?
    name = details.name.strip.presence || raise ArgumentError.new("give the token a name")
    token, secret = ApiToken.create(current_user!.id, name)
    CreatedToken.new(token, secret)
  end

  # revokes a token
  @[AC::Route::DELETE("/:id", status_code: HTTP::Status::NO_CONTENT)]
  def destroy(id : Int64) : Nil
    raise BridgeManager::NotFound.new("there's no token #{id}") unless ApiToken.delete(current_user!.id, id)
  end
end
