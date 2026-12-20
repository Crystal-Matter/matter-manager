require "./spec_helper"

module App
  describe "security" do
    client = AC::SpecHelper.client
    json = SpecSupport.headers

    # signs in with a session cookie, as browsers do
    sign_in = ->(name : String) do
      response = client.post("/auth/developer", headers: json, body: {name: name}.to_json)
      response.status_code.should eq 200
      user = User.update_role(JSON.parse(response.body)["id"].as_i64, User::Role::Viewer).should_not be_nil
      {user, response.headers["Set-Cookie"].split(';').first}
    end

    with_cookie = ->(cookie : String) { json.dup.tap(&.["Cookie"] = cookie) }

    describe "sessions" do
      it "end everywhere when the person signs out" do
        _user, cookie = sign_in.call("Roamer")
        headers = with_cookie.call(cookie)
        client.get("/api/bridges", headers: headers).status_code.should eq 200

        # a session that begins after the sign out, clocks count in seconds
        sleep 1.1.seconds
        client.post("/auth/sign_out", headers: headers).status_code.should eq 204
        client.get("/api/bridges", headers: headers).status_code.should eq 401

        sleep 1.1.seconds
        _user, again = sign_in.call("Roamer")
        client.get("/api/bridges", headers: with_cookie.call(again)).status_code.should eq 200
      end

      it "expire" do
        user, _cookie = sign_in.call("Sleeper")
        cookie_for = ->(signed_in_at : Time?) do
          session = ActionController::Session.new
          session["user_id"] = user.id
          signed_in_at.try { |time| session["signed_in_at"] = time.to_unix }
          cookies = HTTP::Cookies.new
          session.encode(cookies)
          key = ActionController::Session.settings.key
          "#{key}=#{cookies[key].value}"
        end

        fresh = cookie_for.call(Time.utc - SESSION_LIFETIME + 1.hour)
        client.get("/api/users/current", headers: with_cookie.call(fresh)).status_code.should eq 200
        old = cookie_for.call(Time.utc - SESSION_LIFETIME - 1.hour)
        client.get("/api/users/current", headers: with_cookie.call(old)).status_code.should eq 401
        # cookies from before sessions carried their start
        client.get("/api/users/current", headers: with_cookie.call(cookie_for.call(nil))).status_code.should eq 401
      end

      it "aren't kept for 20 years" do
        ActionController::Session.settings.max_age.should eq SESSION_LIFETIME.total_seconds.to_i
      end
    end

    describe "requests from other sites" do
      it "are refused when they come with the session cookie" do
        _user, cookie = sign_in.call("Browser")
        cross = with_cookie.call(cookie).tap(&.["Origin"] = "https://evil.example")
        client.post("/api/updates/check", headers: cross).status_code.should eq 403
        client.post("/auth/sign_out", headers: cross).status_code.should eq 403
        client.post("/auth/developer", headers: json.dup.tap(&.["Origin"] = "null"), body: {name: "x"}.to_json).status_code.should eq 403
        # reading is left to the browser's same origin policy
        client.get("/api/bridges", headers: cross).status_code.should eq 200
        # WebSockets aren't covered by it
        socket = cross.dup.tap { |headers| headers["Upgrade"] = "websocket" }
        client.get("/api/events", headers: socket).status_code.should eq 403
      end

      it "are accepted from the web app, and with a token" do
        _user, cookie = sign_in.call("Browser")
        headers = with_cookie.call(cookie)
        headers["Host"] = "matter.home.example:8540"
        headers["Origin"] = "http://matter.home.example:8540"
        client.post("/api/updates/check", headers: headers).status_code.should eq 200

        _viewer, token = SpecSupport.user("scripted")
        scripted = SpecSupport.headers(token).tap(&.["Origin"] = "https://evil.example")
        client.post("/api/updates/check", headers: scripted).status_code.should eq 200
      end
    end

    it "tells browsers to keep other sites out" do
      response = HTTP::Server::Response.new(IO::Memory.new)
      context = HTTP::Server::Context.new(HTTP::Request.new("GET", "/"), response)
      handler = SecurityHeaders.new
      handler.next = ->(_context : HTTP::Server::Context) { }
      handler.call(context)
      response.headers["X-Frame-Options"].should eq "DENY"
      response.headers["X-Content-Type-Options"].should eq "nosniff"
      response.headers["Content-Security-Policy"].should contain "frame-ancestors 'none'"
      response.headers["Content-Security-Policy"].should contain "default-src 'self'"
    end

    it "refuses oversized sign in requests" do
      body = {name: "a" * 10_000}.to_json
      response = client.post("/auth/developer", headers: json, body: body)
      response.status_code.should eq 413
    end

    it "refuses branches git would read as options" do
      expect_raises(ArgumentError, "isn't a branch") do
        BridgeManager.instance.install("Crystal-Matter/daikin_ac-matter", "--upload-pack=touch /tmp/x")
      end
    end
  end

  describe TrustedProxies do
    it "matches addresses and ranges" do
      networks = TrustedProxies.parse("127.0.0.1, ::1, 172.16.0.0/12, fd00::/8")
      match = ->(address : String) { networks.any?(&.includes?(TrustedProxies.bytes(address).should_not be_nil)) }
      match.call("127.0.0.1").should be_true
      match.call("::ffff:127.0.0.1").should be_true
      match.call("::1").should be_true
      match.call("[::1]").should be_true
      match.call("172.18.0.1").should be_true
      match.call("172.32.0.1").should be_false
      match.call("fd12:3456::1").should be_true
      match.call("2406:2d40::1").should be_false
      match.call("127.0.0.2").should be_false
      TrustedProxies.bytes("not an address").should be_nil
      expect_raises(ArgumentError) { TrustedProxies.parse("10.0.0.0/40") }
      expect_raises(ArgumentError) { TrustedProxies.parse("proxy.local") }
    end

    it "only believes forwarded addresses from a trusted proxy" do
      # straight from the internet, the header is whatever the client typed
      TrustedProxies.client_address("203.0.113.9", "10.0.0.1").should eq "203.0.113.9"
      TrustedProxies.client_address("203.0.113.9", nil, "10.0.0.1").should eq "203.0.113.9"
      # through the proxy on this server
      TrustedProxies.client_address("127.0.0.1", "203.0.113.9").should eq "203.0.113.9"
      TrustedProxies.client_address("::1", nil, "203.0.113.9").should eq "203.0.113.9"
      TrustedProxies.client_address("127.0.0.1", nil).should eq "127.0.0.1"
      # the proxy appends the address it saw, earlier entries are the client's own
      TrustedProxies.client_address("127.0.0.1", "1.2.3.4, 203.0.113.9").should eq "203.0.113.9"
      TrustedProxies.client_address("127.0.0.1", "junk, 203.0.113.9, 127.0.0.1").should eq "203.0.113.9"
      TrustedProxies.client_address("127.0.0.1", "junk").should eq "127.0.0.1"
    end
  end

  describe LocalAccounts::Throttle do
    it "counts attempts as they're made, so attempts at once can't all get through" do
      LocalAccounts::Throttle.reset
      keys = ["ip:203.0.113.9", "user:steve"]
      LocalAccounts::Throttle::FAILURES.times { LocalAccounts::Throttle.attempt(keys).should be_nil }
      LocalAccounts::Throttle.attempt(keys).should_not be_nil
      # either key is enough
      LocalAccounts::Throttle.attempt(["ip:198.51.100.7", "user:steve"]).should_not be_nil
      LocalAccounts::Throttle.attempt(["ip:198.51.100.7", "user:sam"]).should be_nil
      LocalAccounts::Throttle.succeeded(keys)
      LocalAccounts::Throttle.attempt(keys).should be_nil
      LocalAccounts::Throttle.reset
    end
  end
end
