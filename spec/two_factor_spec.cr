require "./spec_helper"

module App
  describe TwoFactor do
    client = AC::SpecHelper.client
    json = SpecSupport.headers

    # the code an authenticator app shows for a secret, `steps` time steps from now
    code_for = ->(secret : String, steps : Int32) do
      TOTP.generate_number_string(secret, (Time.utc.to_unix + steps * TwoFactor::STEP) * 1000)
    end

    # signs in as a developer with a session cookie, as browsers do
    sign_in = ->(name : String) do
      response = client.post("/auth/developer", headers: json, body: {name: name}.to_json)
      response.status_code.should eq 200
      user = User.find?(JSON.parse(response.body)["id"].as_i64).should_not be_nil
      {user, json.dup.tap(&.["Cookie"] = response.headers["Set-Cookie"].split(';').first)}
    end

    # turns two-factor sign in on through the API, returning the secret and recovery codes
    turn_on = ->(headers : HTTP::Headers) do
      setup = JSON.parse(client.post("/api/two_factor/setup", headers: headers).body)
      secret = setup["secret"].as_s
      enabled = client.post("/api/two_factor/enable", headers: headers, body: {code: code_for.call(secret, 0)}.to_json)
      enabled.status_code.should eq 200
      {secret, JSON.parse(enabled.body)["recovery_codes"].as_a.map(&.as_s)}
    end

    before_each { LocalAccounts::Throttle.reset }

    it "matches the codes of RFC 6238" do
      # the RFC's SHA-1 key, "12345678901234567890", and its test times
      secret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
      TOTP.generate_number_string(secret, 59_000_i64).should eq "287082"
      TOTP.generate_number_string(secret, 1_111_111_109_000_i64).should eq "081804"
      TOTP.generate_number_string(secret, 2_000_000_000_000_i64).should eq "279037"
      TwoFactor.totp_step(secret, "287082", Time.unix(59)).should eq 1
      TwoFactor.totp_step(secret, "287082", Time.unix(89)).should eq 1
      TwoFactor.totp_step(secret, "287082", Time.unix(120)).should be_nil
      TwoFactor.totp_step(secret, "28708", Time.unix(59)).should be_nil
    end

    it "is off until someone sets it up, and signing in doesn't change" do
      user, headers = sign_in.call("Plain")
      user.two_factor?.should be_false
      status = JSON.parse(client.get("/api/two_factor", headers: headers).body)
      status["enabled"].as_bool.should be_false
      # a secret that was never confirmed asks for nothing
      client.post("/api/two_factor/setup", headers: headers).status_code.should eq 200
      client.post("/auth/developer", headers: json, body: {name: "Plain"}.to_json).status_code.should eq 200
    end

    it "sets up with a QR code and turns on with a code from the app" do
      user, headers = sign_in.call("Careful")
      setup = JSON.parse(client.post("/api/two_factor/setup", headers: headers).body)
      secret = setup["secret"].as_s
      secret.should match(/\A[A-Z2-7]{32}\z/)
      setup["uri"].as_s.should eq "otpauth://totp/matter-manager%3Acareful?secret=#{secret}&issuer=matter-manager"
      setup["qr_svg"].as_s.should start_with "<svg"

      wrong = client.post("/api/two_factor/enable", headers: headers, body: {code: "000000"}.to_json)
      wrong.status_code.should eq 400
      TwoFactor.enabled?(user.id).should be_false

      enabled = client.post("/api/two_factor/enable", headers: headers, body: {code: code_for.call(secret, 0)}.to_json)
      enabled.status_code.should eq 200
      codes = JSON.parse(enabled.body)["recovery_codes"].as_a.map(&.as_s)
      codes.size.should eq TwoFactor::RECOVERY_CODES
      codes.uniq.size.should eq codes.size
      codes.each(&.should(match(/\A[0-9a-f]{5}-[0-9a-f]{5}\z/)))

      JSON.parse(client.get("/api/users/current", headers: headers).body)["two_factor"].as_bool.should be_true
      client.post("/api/two_factor/setup", headers: headers).status_code.should eq 409
      # only digests of the recovery codes are kept
      stored = Database.db.query_one("SELECT recovery FROM two_factor WHERE user_id = ?", user.id, as: String)
      codes.each { |recovery| stored.should_not contain recovery.delete('-') }
    end

    it "asks for the code after the password, and takes each code once" do
      user, headers = sign_in.call("Guarded")
      secret, _codes = turn_on.call(headers)

      missing = client.post("/auth/developer", headers: json, body: {name: "Guarded"}.to_json)
      missing.status_code.should eq 401
      JSON.parse(missing.body)["two_factor"].as_bool.should be_true
      missing.headers["Set-Cookie"]?.should be_nil

      client.post("/auth/developer", headers: json, body: {name: "Guarded", code: "123456"}.to_json).status_code.should eq 401

      # the code that turned it on was used, the next one signs in
      used = code_for.call(secret, 0)
      client.post("/auth/developer", headers: json, body: {name: "Guarded", code: used}.to_json).status_code.should eq 401
      fresh = code_for.call(secret, 1)
      signed_in = client.post("/auth/developer", headers: json, body: {name: "Guarded", code: " #{fresh[0, 3]} #{fresh[3, 3]} "}.to_json)
      signed_in.status_code.should eq 200
      signed_in.headers["Set-Cookie"]?.should_not be_nil
      JSON.parse(signed_in.body)["id"].should eq user.id
      client.post("/auth/developer", headers: json, body: {name: "Guarded", code: fresh}.to_json).status_code.should eq 401
    end

    it "asks server accounts for it too" do
      with_local_account do
        credentials = {username: "sam", password: "correct horse"}
        first = client.post("/auth/local", headers: json, body: credentials.to_json)
        first.status_code.should eq 200
        headers = json.dup.tap(&.["Cookie"] = first.headers["Set-Cookie"].split(';').first)
        secret, _codes = turn_on.call(headers)

        missing = client.post("/auth/local", headers: json, body: credentials.to_json)
        missing.status_code.should eq 401
        JSON.parse(missing.body)["two_factor"].as_bool.should be_true
        # a wrong password never says whether a code is needed
        wrong = client.post("/auth/local", headers: json, body: {username: "sam", password: "guess"}.to_json)
        JSON.parse(wrong.body)["two_factor"]?.should be_nil

        with_code = client.post("/auth/local", headers: json, body: credentials.merge({code: code_for.call(secret, 1)}).to_json)
        with_code.status_code.should eq 200
      end
    end

    it "signs in once with each recovery code" do
      _user, headers = sign_in.call("Phoneless")
      _secret, codes = turn_on.call(headers)

      body = {name: "Phoneless", code: codes.first.upcase}.to_json
      client.post("/auth/developer", headers: json, body: body).status_code.should eq 200
      client.post("/auth/developer", headers: json, body: body).status_code.should eq 401
      JSON.parse(client.get("/api/two_factor", headers: headers).body)["recovery_codes"].should eq TwoFactor::RECOVERY_CODES - 1
    end

    it "slows down guessing codes" do
      _user, headers = sign_in.call("Target")
      turn_on.call(headers)
      LocalAccounts::Throttle.reset
      LocalAccounts::Throttle::FAILURES.times do
        client.post("/auth/developer", headers: json, body: {name: "Target", code: "000000"}.to_json).status_code.should eq 401
      end
      client.post("/auth/developer", headers: json, body: {name: "Target", code: "000000"}.to_json).status_code.should eq 429
    end

    it "finishes a provider's sign in with the code" do
      user, headers = sign_in.call("Provided")
      secret, _codes = turn_on.call(headers)

      # what the provider's callback leaves in the session
      pending = ->(started : Time) do
        session = ActionController::Session.new
        session["two_factor_user"] = user.id
        session["two_factor_at"] = started.to_unix
        cookies = HTTP::Cookies.new
        session.encode(cookies)
        key = ActionController::Session.settings.key
        json.dup.tap(&.["Cookie"] = "#{key}=#{cookies[key].value}")
      end

      waiting = pending.call(Time.utc)
      # not signed in yet
      client.get("/api/users/current", headers: waiting).status_code.should eq 401
      client.post("/auth/two_factor", headers: waiting, body: {code: "000000"}.to_json).status_code.should eq 401
      late = pending.call(Time.utc - 6.minutes)
      client.post("/auth/two_factor", headers: late, body: {code: code_for.call(secret, 1)}.to_json).status_code.should eq 401
      client.post("/auth/two_factor", headers: json, body: {code: code_for.call(secret, 1)}.to_json).status_code.should eq 401

      done = client.post("/auth/two_factor", headers: waiting, body: {code: code_for.call(secret, 1)}.to_json)
      done.status_code.should eq 200
      signed_in = json.dup.tap(&.["Cookie"] = done.headers["Set-Cookie"].split(';').first)
      JSON.parse(client.get("/api/users/current", headers: signed_in).body)["id"].should eq user.id
    end

    it "turns off with a code, not without one" do
      user, headers = sign_in.call("Leaving")
      secret, _codes = turn_on.call(headers)
      client.post("/api/two_factor/disable", headers: headers, body: {code: "000000"}.to_json).status_code.should eq 400
      TwoFactor.enabled?(user.id).should be_true
      off = client.post("/api/two_factor/disable", headers: headers, body: {code: code_for.call(secret, 1)}.to_json)
      off.status_code.should eq 200
      JSON.parse(off.body)["enabled"].as_bool.should be_false
      client.post("/auth/developer", headers: json, body: {name: "Leaving"}.to_json).status_code.should eq 200
    end

    it "can't be changed with a token, and tokens aren't asked for a code" do
      user, headers = sign_in.call("Scripted")
      _token, secret = ApiToken.create(user.id, "script")
      turn_on.call(headers)
      token_headers = SpecSupport.headers(secret)
      client.get("/api/users/current", headers: token_headers).status_code.should eq 200
      client.post("/api/two_factor/disable", headers: token_headers, body: {code: "000000"}.to_json).status_code.should eq 403
      client.get("/api/two_factor", headers: token_headers).status_code.should eq 403
    end

    it "lets an admin turn it off for someone who lost their phone" do
      _admin, admin_token = FIRST_ADMIN
      user, headers = sign_in.call("Stranded")
      turn_on.call(headers)
      _viewer, viewer_token = SpecSupport.user("not-an-admin")

      client.delete("/api/users/#{user.id}/two_factor", headers: SpecSupport.headers(viewer_token)).status_code.should eq 403
      client.delete("/api/users/#{user.id}/two_factor", headers: SpecSupport.headers(admin_token)).status_code.should eq 204
      TwoFactor.enabled?(user.id).should be_false
      client.post("/auth/developer", headers: json, body: {name: "Stranded"}.to_json).status_code.should eq 200
    end

    it "goes with the person when they're removed" do
      user, headers = sign_in.call("Removed")
      turn_on.call(headers)
      User.delete(user.id)
      Database.db.scalar("SELECT COUNT(*) FROM two_factor WHERE user_id = ?", user.id).should eq 0
    end
  end
end

# a host's /etc with one person, their password is "correct horse"
private def with_local_account(&)
  directory = File.join(SPEC_HOME, "etc-#{Random::Secure.hex(4)}")
  Dir.mkdir_p(directory)
  File.write(File.join(directory, "passwd"), "sam:x:1001:1001::/home/sam:/bin/zsh\n")
  sha512 = "$6$abcdefgh$yIZAF3gQPvtKZO/9qOJKffAKKbtS3ef3qmwyugk4uWVjX8YZf/GV3A8SkFxEPY0T56CcilGrHKLffBsp6dLMG."
  File.write(File.join(directory, "shadow"), "sam:#{sha512}:20000:0:99999:7:::\n")
  File.write(File.join(directory, "group"), "sam:x:1001:\n")
  previous = App::LocalAccounts.directory
  App::LocalAccounts.directory = directory
  yield
ensure
  App::LocalAccounts.directory = previous if previous
  FileUtils.rm_rf(directory) if directory
end
