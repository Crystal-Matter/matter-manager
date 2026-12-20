# Two-factor sign in for the signed in person: a code from an authenticator app,
# asked for after their password or sign in provider
@[AC::MCP(hide: true)]
class App::TwoFactorSettings < App::Base
  base "/api/two_factor"

  # Changed in the web app only: a token can't lock its owner out, or take the
  # second factor away
  @[AC::Route::Filter(:before_action)]
  def authenticate
    current_user!
    raise Forbidden.new("tokens can't change two-factor sign in") if request.headers["Authorization"]?
  end

  # whether it's on, and how many recovery codes are left
  @[AC::Route::GET("/")]
  def show : TwoFactor::Status
    TwoFactor.status(current_user!.id)
  end

  # starts setting it up: a secret for the authenticator app, as a QR code. Nothing
  # changes at sign in until a code from the app is confirmed
  @[AC::Route::POST("/setup")]
  def setup : TwoFactor::Setup
    TwoFactor.setup(current_user!)
  end

  struct Code
    include JSON::Serializable
    getter code : String

    def initialize(@code)
    end
  end

  struct RecoveryCodes
    include JSON::Serializable
    # each signs in once in place of a code, they aren't shown again
    getter recovery_codes : Array(String)

    def initialize(@recovery_codes)
    end
  end

  # turns it on with a code from the authenticator app, returning the recovery codes
  @[AC::Route::POST("/enable", body: :confirmation, max_body_bytes: 4096)]
  def enable(confirmation : Code) : RecoveryCodes
    user = current_user!
    codes = guarded(user) { TwoFactor.enable(user.id, confirmation.code) }
    RecoveryCodes.new(codes || raise ArgumentError.new("that code isn't right, check the time on your phone and try the next one"))
  end

  # turns it off, with a current code or a recovery code
  @[AC::Route::POST("/disable", body: :confirmation, max_body_bytes: 4096)]
  def disable(confirmation : Code) : TwoFactor::Status
    user = current_user!
    if TwoFactor.enabled?(user.id)
      right = guarded(user) { TwoFactor.verify(user.id, confirmation.code) || nil }
      raise ArgumentError.new("that code isn't right") unless right
    end
    TwoFactor.disable(user.id)
    TwoFactor.status(user.id)
  end

  # codes are six digits, so guesses are counted like passwords are
  private def guarded(user : User, &)
    keys = ["2fa:#{user.id}"]
    if wait = LocalAccounts::Throttle.attempt(keys)
      raise TooManyRequests.new("too many attempts, try again in #{(wait.total_minutes.ceil).to_i} minutes")
    end
    result = yield
    LocalAccounts::Throttle.succeeded(keys) if result
    result
  end
end
