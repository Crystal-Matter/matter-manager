require "multi_auth"
require "multi_auth/providers/generic_oauth2"
require "random/secure"

# Signing in with an account on the server, or with Google, GitHub or Microsoft.
# The first person to sign in becomes the admin, everyone after them waits for
# an admin to let them in.
@[AC::MCP(hide: true)]
class App::Auth < App::Base
  base "/auth"

  record Provider, id : String, name : String do
    include JSON::Serializable
  end

  PROVIDER_NAMES = {"google" => "Google", "github" => "GitHub", "microsoft" => "Microsoft"}

  class_getter providers : Array(Provider) { configure_providers }

  # Registers the providers whose client ID and secret are set in the environment
  def self.configure_providers : Array(Provider)
    configured = [] of Provider
    {"google", "github"}.each do |id|
      key = ENV["#{id.upcase}_CLIENT_ID"]?.presence
      secret = ENV["#{id.upcase}_CLIENT_SECRET"]?.presence
      next unless key && secret
      MultiAuth.config(id, key, secret)
      configured << Provider.new(id, PROVIDER_NAMES[id])
    end

    key = ENV["MICROSOFT_CLIENT_ID"]?.presence
    secret = ENV["MICROSOFT_CLIENT_SECRET"]?.presence
    if key && secret
      tenant = ENV["MICROSOFT_TENANT"]?.presence || "common"
      MultiAuth.config("microsoft") do |redirect_uri, _id|
        MultiAuth::Provider::GenericOAuth2.new(
          provider_name: "microsoft",
          redirect_uri: redirect_uri,
          key: key,
          secret: secret,
          site: "https://login.microsoftonline.com",
          authorize_url: "/#{tenant}/oauth2/v2.0/authorize",
          token_url: "/#{tenant}/oauth2/v2.0/token",
          authentication_scheme: "request_body",
          user_profile_url: "https://graph.microsoft.com/oidc/userinfo",
          scopes: "openid profile email",
          info_mappings: {"uid" => "sub", "name" => "name", "email" => "email"},
        ).as(MultiAuth::Provider)
      end
      configured << Provider.new("microsoft", PROVIDER_NAMES["microsoft"])
    end
    configured
  end

  SCOPES = {
    "google" => "openid email profile",
    "github" => "read:user user:email",
  }

  struct SignInOptions
    include JSON::Serializable

    getter providers : Array(App::Auth::Provider)
    getter? developer : Bool
    # true until the first person signs in, they become the admin
    getter? first_user : Bool
    # signing in with an account on the server, unless LOCAL_SIGN_IN is false
    getter? local : Bool
    # why accounts on the server can't be used right now
    getter local_problem : String?

    def initialize(@providers, @developer, @first_user, @local, @local_problem)
    end
  end

  # the ways to sign in
  @[AC::Route::GET("/providers")]
  def sign_in_options : SignInOptions
    problem = LOCAL_SIGN_IN ? LocalAccounts.problem : nil
    Log.warn { "signing in with server accounts isn't available: #{problem}" } if problem
    SignInOptions.new(Auth.providers, DEVELOPER_SIGN_IN, User.count.zero?, LOCAL_SIGN_IN, problem)
  end

  struct Credentials
    include JSON::Serializable
    getter username : String
    getter password : String
    # from the person's authenticator app, or a recovery code, when they've set up
    # two-factor sign in. Without it the answer is a 401 with `two_factor: true`
    getter code : String? = nil

    def initialize(@username, @password, @code = nil)
    end
  end

  # signs in with a user account on the server and its password
  @[AC::Route::POST("/local", body: :credentials, max_body_bytes: 4096)]
  def local(credentials : Credentials) : User
    raise Forbidden.new("signing in with server accounts is turned off") unless LOCAL_SIGN_IN
    if problem = LocalAccounts.problem
      raise Forbidden.new("signing in with server accounts isn't available: #{problem}")
    end
    username = credentials.username.strip
    # longer than any account's name or password, and hashing isn't free
    if username.size > LocalAccounts::MAXIMUM_USERNAME || credentials.password.bytesize > LocalAccounts::MAXIMUM_PASSWORD
      raise Unauthorized.new("the username or password isn't right")
    end
    keys = ["ip:#{Auth.throttle_address(client_ip)}", "user:#{username.downcase}"]
    # counted before the password is checked, so attempts made at once can't all get through
    if wait = LocalAccounts::Throttle.attempt(keys)
      raise TooManyRequests.new("too many attempts, try again in #{(wait.total_minutes.ceil).to_i} minutes")
    end

    account = LocalAccounts.authenticate(username, credentials.password)
    unless account
      Log.warn { "server account sign in failed for #{username.inspect} from #{client_ip}" }
      raise Unauthorized.new("the username or password isn't right")
    end
    check_two_factor("local", account.name, credentials.code)
    LocalAccounts::Throttle.succeeded(keys)
    start_session User.sign_in("local", account.name, account.full_name, nil, nil)
  end

  # starts signing in with a provider
  @[AC::Route::GET("/:provider")]
  def sign_in(provider : String) : Nil
    raise BridgeManager::NotFound.new("#{provider} sign in isn't configured") unless Auth.providers.any?(&.id.==(provider))
    state = Random::Secure.urlsafe_base64(24)
    session["oauth_state"] = state
    session["oauth_provider"] = provider
    redirect_to MultiAuth.make(provider, callback_url(provider)).authorize_uri(scope: SCOPES[provider]?, state: state)
  end

  # where providers send people back to
  @[AC::Route::GET("/:provider/callback")]
  def callback(provider : String, state : String? = nil, error : String? = nil) : Nil
    expected = session["oauth_state"]?.as?(String)
    expected_provider = session["oauth_provider"]?.as?(String)
    session.delete("oauth_state")
    session.delete("oauth_provider")

    if error || state.nil? || expected.nil? || state != expected || provider != expected_provider
      Log.warn { "sign in with #{provider} failed: #{error || "the state didn't match"}" }
      redirect_to "/#/sign-in?error=#{URI.encode_www_form(error || "sign in failed, please try again")}"
      return
    end

    params = request.query_params.to_h
    oauth_user = MultiAuth.make(provider, callback_url(provider)).user(params)
    name = oauth_user.name.presence || oauth_user.nickname.presence || oauth_user.email.presence || "#{PROVIDER_NAMES[provider]? || provider} user"
    existing = User.find_by?(provider, oauth_user.uid)
    if existing && existing.two_factor?
      # not signed in yet: the sign in page asks for the code, then `two_factor`
      session.clear
      session["two_factor_user"] = existing.id
      session["two_factor_at"] = Time.utc.to_unix
      redirect_to "/#/sign-in?two_factor=1"
      return
    end
    start_session User.sign_in(provider, oauth_user.uid, name, oauth_user.email, oauth_user.image)
    redirect_to "/"
  end

  # how long there is to enter the code after signing in with a provider
  TWO_FACTOR_WINDOW = 5.minutes

  struct TwoFactorCode
    include JSON::Serializable
    getter code : String

    def initialize(@code)
    end
  end

  # finishes signing in with a provider, with the code from the person's
  # authenticator app or a recovery code
  @[AC::Route::POST("/two_factor", body: :answer, max_body_bytes: 4096)]
  def two_factor(answer : TwoFactorCode) : User
    id = session["two_factor_user"]?.as?(Int64)
    started = session["two_factor_at"]?.as?(Int64)
    unless id && started && Time.utc.to_unix - started <= TWO_FACTOR_WINDOW.total_seconds
      session.clear
      raise Unauthorized.new("that took too long, sign in again")
    end
    user = User.find?(id) || raise Unauthorized.new("sign in again")
    keys = ["ip:#{Auth.throttle_address(client_ip)}", "2fa:#{id}"]
    if wait = LocalAccounts::Throttle.attempt(keys)
      raise TooManyRequests.new("too many attempts, try again in #{(wait.total_minutes.ceil).to_i} minutes")
    end
    unless TwoFactor.verify(id, answer.code)
      Log.warn { "two-factor code refused for #{user.name.inspect} from #{client_ip}" }
      raise Unauthorized.new("that code isn't right")
    end
    LocalAccounts::Throttle.succeeded(keys)
    start_session User.sign_in(user.provider, user.uid, user.name, user.email, user.image)
  end

  # Raises unless the person's second factor checks out, when they've set one up.
  # Called once their password is known to be right.
  private def check_two_factor(provider : String, uid : String, code : String?) : Nil
    user = User.find_by?(provider, uid) || return
    return unless user.two_factor?
    code = code.try(&.strip.presence) || raise TwoFactorRequired.new("enter the code from your authenticator app")
    keys = ["2fa:#{user.id}"]
    if wait = LocalAccounts::Throttle.attempt(keys)
      raise TooManyRequests.new("too many attempts, try again in #{(wait.total_minutes.ceil).to_i} minutes")
    end
    unless TwoFactor.verify(user.id, code)
      Log.warn { "two-factor code refused for #{user.name.inspect} from #{client_ip}" }
      raise Unauthorized.new("that code isn't right")
    end
    LocalAccounts::Throttle.succeeded(keys)
  end

  struct DeveloperSignIn
    include JSON::Serializable
    getter name : String
    getter code : String? = nil

    def initialize(@name, @code = nil)
    end
  end

  # signs in without a provider, only when DEVELOPER_SIGN_IN=true
  @[AC::Route::POST("/developer", body: :details, max_body_bytes: 4096)]
  def developer(details : DeveloperSignIn) : User
    raise Forbidden.new("developer sign in is disabled") unless DEVELOPER_SIGN_IN
    name = details.name.strip.presence || raise ArgumentError.new("a name is required")
    check_two_factor("developer", name.downcase, details.code)
    start_session User.sign_in("developer", name.downcase, name, nil, nil)
  end

  # signs out, everywhere the person is signed in. API tokens keep working
  @[AC::Route::POST("/sign_out", status_code: HTTP::Status::NO_CONTENT)]
  def sign_out : Nil
    if request.headers["Authorization"]?.nil? && (user = current_user)
      User.end_sessions(user.id)
    end
    session.clear
  end

  # The address sign in attempts are counted against. An IPv6 network hands out a
  # whole /64 to each home, so it counts as one address. IPv4 clients reach a
  # server listening on `::` as `::ffff:a.b.c.d`, the IPv4 address is used.
  def self.throttle_address(address : String) : String
    address = address.split(',').first?.to_s.strip.lchop('[').split(']').first?.to_s.split('%').first?.to_s
    return address.lchop("::ffff:") if address.starts_with?("::ffff:") && address.count('.') == 3
    return address unless address.includes?(':') && Socket::IPAddress.valid_v6?(address)

    head, gap, tail = address.partition("::")
    head_words = head.split(':', remove_empty: true)
    tail_words = tail.split(':', remove_empty: true)
    words = gap.empty? ? head_words : head_words + Array.new(8 - head_words.size - tail_words.size, "0") + tail_words
    "#{words.first(4).join(':', &.to_i(16).to_s(16))}::/64"
  end

  private def callback_url(provider : String) : String
    base = PUBLIC_URL || begin
      scheme = request.headers["X-Forwarded-Proto"]? || "http"
      "#{scheme}://#{request.headers["Host"]? || "localhost:#{DEFAULT_PORT}"}"
    end
    "#{base}/auth/#{provider}/callback"
  end
end
