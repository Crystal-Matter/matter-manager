require "./spec_helper"

# a host's /etc with people, a system account and accounts that can't sign in,
# every password is "correct horse"
private def with_accounts(group : String? = nil, &)
  directory = File.join(SPEC_HOME, "etc-#{Random::Secure.hex(4)}")
  Dir.mkdir_p(directory)
  File.write(File.join(directory, "passwd"), <<-PASSWD)
    root:x:0:0:root:/root:/bin/bash
    daemon:x:1:1:daemon:/usr/sbin:/usr/sbin/nologin
    steve:x:1000:1000:Steve Example,,,:/home/steve:/bin/bash
    sam:x:1001:1001::/home/sam:/bin/zsh
    locked:x:1002:1002:Locked:/home/locked:/bin/bash
    service:x:1003:1003:Service:/srv:/usr/sbin/nologin
    PASSWD
  yescrypt = "$y$j9T$xtU5hhGAWYCr/qK6V5Peo1$7jig/bDwm.FI29Bi8JHT4lpu/g26XZE6oFj4eMUxjf5"
  sha512 = "$6$abcdefgh$yIZAF3gQPvtKZO/9qOJKffAKKbtS3ef3qmwyugk4uWVjX8YZf/GV3A8SkFxEPY0T56CcilGrHKLffBsp6dLMG."
  File.write(File.join(directory, "shadow"), <<-SHADOW)
    root:#{yescrypt}:20000:0:99999:7:::
    daemon:*:20000:0:99999:7:::
    steve:#{yescrypt}:20000:0:99999:7:::
    sam:#{sha512}:20000:0:99999:7:::
    locked:!#{yescrypt}:20000:0:99999:7:::
    service:#{yescrypt}:20000:0:99999:7:::
    SHADOW
  File.write(File.join(directory, "group"), "sudo:x:27:steve\nsam:x:1001:\nmatter:x:1500:sam,other\n")
  previous = {App::LocalAccounts.directory, App::LocalAccounts.group}
  App::LocalAccounts.directory = directory
  App::LocalAccounts.group = group
  App::LocalAccounts::Throttle.reset
  yield directory
ensure
  App::LocalAccounts.directory, App::LocalAccounts.group = previous if previous
  FileUtils.rm_rf(directory) if directory
end

module App
  describe LocalAccounts do
    it "checks yescrypt and SHA-512 passwords" do
      with_accounts do
        LocalAccounts.problem.should be_nil
        account = LocalAccounts.authenticate("steve", "correct horse").should_not be_nil
        account.full_name.should eq "Steve Example"
        LocalAccounts.authenticate("sam", "correct horse").try(&.full_name).should eq "sam"
        LocalAccounts.authenticate("steve", "Correct horse").should be_nil
        LocalAccounts.authenticate("steve", "").should be_nil
        LocalAccounts.authenticate("nobody-here", "correct horse").should be_nil
      end
    end

    it "refuses root, system and locked accounts, and ones without a login shell" do
      with_accounts do
        {"root", "daemon", "locked", "service"}.each do |name|
          LocalAccounts.authenticate(name, "correct horse").should be_nil
        end
      end
    end

    it "limits sign in to a group's members, by membership or primary group" do
      with_accounts(group: "matter") do
        LocalAccounts.authenticate("steve", "correct horse").should be_nil
        LocalAccounts.authenticate("sam", "correct horse").should_not be_nil
      end
      with_accounts(group: "sam") do
        LocalAccounts.authenticate("sam", "correct horse").should_not be_nil
      end
    end

    it "says why accounts can't be used" do
      with_accounts do |directory|
        File.delete(File.join(directory, "shadow"))
        LocalAccounts.problem.to_s.should contain "shadow isn't there"
      end
    end
  end

  describe Auth do
    client = AC::SpecHelper.client
    json = HTTP::Headers{"Content-Type" => "application/json", "Accept" => "application/json"}

    it "offers server accounts and signs in with them" do
      with_accounts do
        options = JSON.parse(client.get("/auth/providers", headers: json).body)
        options["local"].as_bool.should be_true
        options["local_problem"]?.should be_nil

        response = client.post("/auth/local", body: {username: "steve", password: "correct horse"}.to_json, headers: json)
        response.status_code.should eq 200
        user = JSON.parse(response.body)
        user["provider"].should eq "local"
        user["uid"].should eq "steve"
        user["name"].should eq "Steve Example"

        # the session cookie signs the browser in
        cookie = response.headers["Set-Cookie"].split(';').first
        current = client.get("/api/users/current", headers: json.dup.tap(&.["Cookie"] = cookie))
        JSON.parse(current.body)["uid"].should eq "steve"
      end
    end

    it "refuses wrong passwords, then slows guessing down" do
      with_accounts do
        LocalAccounts::Throttle::FAILURES.times do
          response = client.post("/auth/local", body: {username: "sam", password: "guess"}.to_json, headers: json)
          response.status_code.should eq 401
        end
        response = client.post("/auth/local", body: {username: "sam", password: "correct horse"}.to_json, headers: json)
        response.status_code.should eq 429
        JSON.parse(response.body)["error"].as_s.should contain "try again in 15 minutes"
      end
    end
  end
end

describe App::Auth do
  it "counts sign in attempts per IPv4 address and per IPv6 /64" do
    App::Auth.throttle_address("192.168.4.20").should eq "192.168.4.20"
    App::Auth.throttle_address("::ffff:192.168.4.20").should eq "192.168.4.20"
    App::Auth.throttle_address("2406:2d40:4456:1600:898a:364a:a48b:f509").should eq "2406:2d40:4456:1600::/64"
    App::Auth.throttle_address("[2406:2d40:4456:1600::1]").should eq "2406:2d40:4456:1600::/64"
    App::Auth.throttle_address("2406:2d40::abcd").should eq "2406:2d40:0:0::/64"
    App::Auth.throttle_address("fe80::1%eth0").should eq "fe80:0:0:0::/64"
    App::Auth.throttle_address("::1").should eq "0:0:0:0::/64"
    App::Auth.throttle_address("2406:2d40:4456:1600::5, 10.0.0.1").should eq "2406:2d40:4456:1600::/64"
    App::Auth.throttle_address("not an address").should eq "not an address"
    App::Auth.throttle_address("").should eq ""
  end
end

describe App::Base do
  it "reads IPv4 and IPv6 client addresses from the connection" do
    App::Base.connection_address(Socket::IPAddress.new("192.168.4.20", 5000)).should eq "192.168.4.20"
    App::Base.connection_address(Socket::IPAddress.new("::ffff:192.168.4.20", 5000)).should eq "192.168.4.20"
    App::Base.connection_address(Socket::IPAddress.new("2406:2d40:4456:1600::5", 5000)).should eq "2406:2d40:4456:1600::5"
    App::Base.connection_address(nil).should eq "127.0.0.1"
  end
end
