require "./spec_helper"

MANAGER_CONTAINER = "0123456789abcdef" * 4

# A fake Docker Engine on a UNIX socket, answering the requests the manager makes
# ameba:disable Metrics/CyclomaticComplexity
private def with_fake_docker(&)
  path = File.join(SPEC_HOME, "fake-#{Random::Secure.hex(4)}.sock")
  requests = [] of String
  # the update helper, once the manager has created it
  helper = nil.as(String?)
  server = HTTP::Server.new do |context|
    requests << "#{context.request.method} #{context.request.resource}"
    case context.request.path
    when "/v1.47/containers/create"
      helper = context.request.body.try(&.gets_to_end)
      requests << "helper #{helper}"
      context.response.print %({"Id": "helper1"})
    when "/v1.47/containers/helper1/start"
      context.response.status_code = 204
    when "/v1.47/containers/helper1/json", "/v1.47/containers/matter-manager-update/json"
      if context.request.method == "GET" && helper
        context.response.print({
          Id: "helper1", Name: "/matter-manager-update", Image: "sha256:new",
          State: {Status: "exited", Running: false, ExitCode: 1}, Config: {Image: "stakach/daikin_ac-matter:latest"},
        }.to_json)
      else
        context.response.status_code = 404
        context.response.print %({"message": "No such container"})
      end
    when "/v1.47/containers/helper1", "/v1.47/containers/matter-manager-update"
      helper = nil
      context.response.status_code = 204
    when "/v1.47/containers/helper1/logs"
      text = "2026-12-20T01:02:03.000000000Z no configuration file provided: not found\n"
      context.response.write_byte(2_u8)
      context.response.write(Bytes[0, 0, 0])
      context.response.write_bytes(text.bytesize.to_u32, IO::ByteFormat::BigEndian)
      context.response.print text
    when "/v1.47/images/sha256:running"
      context.response.print %([{"Deleted": "sha256:running"}])
    when "/_ping"
      context.response.headers["API-Version"] = "1.52"
      context.response.print "OK"
    when "/v1.47/containers/json"
      context.response.content_type = "application/json"
      context.response.print [{
        Id: "abc123def4567890", Names: ["/daikin"], Image: "stakach/daikin_ac-matter:latest",
        State: "running", Status: "Up 2 minutes", Labels: {"com.docker.compose.service" => "daikin_ac-matter"},
      }].to_json
    when "/v1.47/containers/#{MANAGER_CONTAINER}/json"
      context.response.print({
        Id: MANAGER_CONTAINER, Name: "/matter-manager", Image: "sha256:running", RestartCount: 0,
        State: {Status: "running", Running: true},
        Config: {Image: "stakach/daikin_ac-matter:latest", User: "1000:1000", Labels: {
          "com.docker.compose.project.working_dir"  => "/home/pi/matter manager",
          "com.docker.compose.project"              => "matter-manager",
          "com.docker.compose.service"              => "matter-manager",
          "com.docker.compose.project.config_files" => "/home/pi/matter manager/docker-compose.yml",
        }},
        HostConfig: {GroupAdd: ["999", "42"]},
        Mounts: [
          {Source: "/run/user/1000/docker.sock", Destination: App::DOCKER_SOCKET},
          {Source: "/home/pi/matter manager", Destination: "/install"},
        ],
      }.to_json)
    when "/v1.47/containers/missing/json"
      context.response.status_code = 404
      context.response.print %({"message": "No such container: missing"})
    when "/v1.47/containers/abc/logs"
      io = context.response
      frame = ->(stream : UInt8, text : String) do
        io.write_byte(stream)
        io.write(Bytes[0, 0, 0])
        io.write_bytes(text.bytesize.to_u32, IO::ByteFormat::BigEndian)
        io.print text
      end
      frame.call(1_u8, "2026-12-12T01:02:03.000000000Z Matter manual pairing ")
      frame.call(1_u8, "code: 3497-011-2332\n2026-12-12T01:02:04.000000000Z started\n")
      frame.call(2_u8, "2026-12-12T01:02:05.000000000Z WARN unit offline\n")
    when "/v1.47/containers/abc/restart"
      context.response.status_code = 204
    when "/v1.47/images/stakach/daikin_ac-matter:latest/json"
      context.response.print({Id: "sha256:new", RepoTags: ["stakach/daikin_ac-matter:latest"],
                              RepoDigests: ["stakach/daikin_ac-matter@sha256:aaa"]}.to_json)
    when "/v1.47/images/stakach/missing:latest/json"
      context.response.status_code = 404
      context.response.print %({"message": "No such image"})
    when "/v1.47/distribution/stakach/daikin_ac-matter:latest/json"
      context.response.print %({"Descriptor": {"digest": "sha256:bbb", "size": 1609}, "Platforms": []})
    when "/v1.47/images/create"
      if context.request.query_params["fromImage"] == "stakach/broken"
        context.response.print %({"status":"Pulling from stakach/broken","id":"latest"}\n)
        context.response.print %({"errorDetail":{"message":"manifest unknown"},"error":"manifest unknown"}\n)
      else
        [
          %({"status":"Pulling from stakach/daikin_ac-matter","id":"latest"}),
          %({"status":"Pulling fs layer","progressDetail":{},"id":"one"}),
          %({"status":"Pulling fs layer","progressDetail":{},"id":"two"}),
          %({"status":"Pulling fs layer","progressDetail":{},"id":"cached"}),
          %({"status":"Already exists","progressDetail":{"hidecounts":true},"id":"cached"}),
          %({"status":"Downloading","progressDetail":{"current":250,"total":1000},"id":"one"}),
          %({"status":"Download complete","progressDetail":{"hidecounts":true},"id":"one"}),
          %({"status":"Downloading","progressDetail":{"current":500,"total":3000},"id":"two"}),
          %({"status":"Downloading","progressDetail":{"current":3000,"total":3000},"id":"two"}),
          %({"status":"Status: Downloaded newer image for stakach/daikin_ac-matter:latest"}),
        ].each { |line| context.response.print line, "\n" }
      end
    when "/v1.47/images/json"
      context.response.print [
        {Id: "sha256:old", RepoTags: [] of String, RepoDigests: ["stakach/daikin_ac-matter@sha256:old"]},
        {Id: "sha256:used", RepoTags: [] of String, RepoDigests: ["stakach/daikin_ac-matter@sha256:used"]},
        {Id: "sha256:other", RepoTags: [] of String, RepoDigests: ["someone/else@sha256:other"]},
      ].to_json
    when "/v1.47/images/sha256:old"
      context.response.print %([{"Deleted": "sha256:old"}])
    when "/v1.47/images/sha256:used"
      context.response.status_code = 409
      context.response.print %({"message": "image is being used by running container"})
    else
      context.response.status_code = 500
      context.response.print %({"message": "unexpected #{context.request.path}"})
    end
  end
  server.bind_unix(path)
  spawn { server.listen }
  Fiber.yield
  begin
    yield App::Docker.new(path), requests
  ensure
    server.close
    File.delete?(path)
  end
end

module App
  describe ManagerUpdate do
    it "finds the manager's container from its mounts" do
      mountinfo = <<-TEXT
        1170 1153 0:120 / / rw,relatime master:1 - overlay overlay rw
        1182 1170 8:32 /var/lib/docker/containers/#{MANAGER_CONTAINER}/resolv.conf /etc/resolv.conf rw - ext4 /dev/sdc rw
        1183 1170 8:32 /var/lib/docker/containers/#{MANAGER_CONTAINER}/hostname /etc/hostname rw - ext4 /dev/sdc rw
        TEXT
      ManagerUpdate.container_id(mountinfo).should eq MANAGER_CONTAINER
      ManagerUpdate.container_id("1170 1153 0:120 / / rw - overlay overlay rw").should be_nil
    end

    it "compares the image the manager runs with its registry, and says how to update" do
      mountinfo = File.join(SPEC_HOME, "mountinfo-#{Random::Secure.hex(4)}")
      File.write(mountinfo, "1183 1170 8:32 /var/lib/docker/containers/#{MANAGER_CONTAINER}/hostname /etc/hostname rw - ext4 /dev/sdc rw\n")
      with_fake_docker do |docker, _requests|
        status = ManagerUpdate.new(docker, mountinfo).check
        status.image.should eq "stakach/daikin_ac-matter:latest"
        status.directory.should eq "/home/pi/matter manager"
        update = status.update || fail "no update status"
        update.reasons.should eq ["A newer image is available", "A downloaded image isn't running yet"]
        update.latest_digest.should eq "sha256:bbb"
        status.commands.should eq [
          "cd '/home/pi/matter manager'",
          "curl -fsSLO #{ManagerUpdate::INSTALL_SCRIPT}",
          "INSTALL_DIR='/home/pi/matter manager' sh install.sh",
        ]
        ManagerUpdate.quote("/home/pi/matter-manager").should eq "/home/pi/matter-manager"
        ManagerUpdate.quote("/srv/it's here").should eq "'/srv/it'\\''s here'"
      end
    ensure
      File.delete?(mountinfo) if mountinfo
    end

    it "updates itself with a helper container that runs compose for its project" do
      mountinfo = File.join(SPEC_HOME, "mountinfo-#{Random::Secure.hex(4)}")
      File.write(mountinfo, "1183 1170 8:32 /var/lib/docker/containers/#{MANAGER_CONTAINER}/hostname /etc/hostname rw - ext4 /dev/sdc rw\n")
      with_fake_docker do |docker, requests|
        update = ManagerUpdate.new(docker, mountinfo, restart_timeout: 20.milliseconds)
        steps = [] of String
        update.on_change = -> { update.status.progress.try { |progress| steps << progress.step }; nil }
        update.check.can_update?.should be_true

        # the fake helper exits 1, as compose would when it can't find its file
        update.apply(wait: true)
        update.updating?.should be_false
        steps.uniq.should eq ["Downloading stakach/daikin_ac-matter:latest", "Restarting the manager"]

        helper = JSON.parse(requests.find!(&.starts_with?("helper ")).lchop("helper "))
        helper["Image"].should eq "stakach/daikin_ac-matter:latest"
        helper["User"].should eq "1000:1000"
        helper["HostConfig"]["GroupAdd"].should eq ["999", "42"]
        helper["HostConfig"]["Binds"].should eq [
          "/run/user/1000/docker.sock:/var/run/docker.sock",
          "/home/pi/matter manager:/home/pi/matter manager:ro",
        ]
        command = helper["Entrypoint"].as_a.map(&.as_s)
        # a clean environment, so the image's MANAGER_HOME doesn't override .env
        command[0, 2].should eq ["env", "-i"]
        command.none?(&.starts_with?("MANAGER_HOME")).should be_true
        command[command.index!("docker")..].should eq [
          "docker", "compose", "--project-directory", "/home/pi/matter manager", "--project-name", "matter-manager",
          "--file", "/home/pi/matter manager/docker-compose.yml", "up", "--detach", "--no-build", "matter-manager",
        ]
        requests.should contain "POST /v1.47/containers/helper1/start"

        status = update.status
        status.progress.should be_nil
        status.error.to_s.should contain "docker compose couldn't recreate the manager"
        status.error.to_s.should contain "no configuration file provided"

        # the next check removes the helper and the image the update replaced
        Setting[ManagerUpdate::STALE_IMAGE_SETTING]?.should be_nil
        requests.should contain "DELETE /v1.47/containers/helper1?force=1"
        requests.should contain "DELETE /v1.47/images/sha256:running"
      end
    ensure
      File.delete?(mountinfo) if mountinfo
    end

    it "can't update itself when compose didn't start it" do
      details = Docker::Details.from_json({
        Id: MANAGER_CONTAINER, Name: "/matter-manager", Image: "sha256:running",
        State: {Status: "running", Running: true}, Config: {Image: "stakach/matter-manager:latest"},
      }.to_json)
      expect_raises(ManagerUpdate::Unavailable, /docker compose/) { ManagerUpdate.helper(details) }
    end

    it "says when it isn't running in a container" do
      with_fake_docker do |docker, _requests|
        status = ManagerUpdate.new(docker, "/nonexistent/mountinfo").check
        status.image.should be_nil
        status.update.try(&.error).should_not be_nil
        status.commands.first.should eq "cd ~/matter-manager"
        status.can_update?.should be_false
      end
    end
  end

  describe Docker do
    it "lists a compose project's containers" do
      with_fake_docker do |docker, requests|
        docker.available?.should be_true
        containers = docker.project_containers("mm-daikin")
        containers.map(&.name).should eq ["daikin"]
        containers.first.labels["com.docker.compose.service"].should eq "daikin_ac-matter"
        URI.decode_www_form(requests.last).should contain %("label":["com.docker.compose.project=mm-daikin"])
      end
    end

    it "returns nil for a container that doesn't exist and raises for other errors" do
      with_fake_docker do |docker, _requests|
        docker.inspect?("missing").should be_nil
        expect_raises(Docker::Error, "unexpected /v1.47/containers/other/json") { docker.inspect?("other") }
        docker.restart("abc")
      end
    end

    it "splits multiplexed logs into lines, even across frames" do
      with_fake_docker do |docker, _requests|
        lines = docker.logs("abc", tail: 10)
        lines.map { |line| {line.stream, line.text} }.should eq [
          {"stdout", "Matter manual pairing code: 3497-011-2332"},
          {"stdout", "started"},
          {"stderr", "WARN unit offline"},
        ]
        lines.first.time.should eq Time.utc(2026, 12, 12, 1, 2, 3)
      end
    end

    it "speaks an older daemon's API version" do
      Docker.older?("1.44", "1.47").should be_true
      Docker.older?("1.52", "1.47").should be_false
      Docker.older?("1.47", "1.47").should be_false
    end

    it "reports an unreachable socket" do
      docker = Docker.new(File.join(SPEC_HOME, "nothing.sock"))
      docker.available?.should be_false
      error = expect_raises(Docker::Error) { docker.project_containers("mm-x") }
      error.status.should eq 503
    end

    it "reads local images and the registry's digest" do
      with_fake_docker do |docker, _requests|
        image = docker.image?("stakach/daikin_ac-matter:latest").should_not be_nil
        image.digests_for("stakach/daikin_ac-matter").should eq ["sha256:aaa"]
        image.digests_for("stakach/other").should be_empty
        docker.image?("stakach/missing:latest").should be_nil
        docker.registry_digest("stakach/daikin_ac-matter:latest").should eq "sha256:bbb"
      end
    end

    it "pulls an image, reporting progress, and raises an error the stream reports" do
      with_fake_docker do |docker, requests|
        percents = [] of Int32?
        last = nil
        docker.pull("stakach/daikin_ac-matter:latest") do |progress|
          percents << progress.percent
          last = progress
        end
        requests.last.should eq "POST /v1.47/images/create?fromImage=stakach%2Fdaikin_ac-matter&tag=latest"
        # two's size is estimated from one's until it starts: 25% of ~2000, then
        # 1000 of 2000. two turns out bigger, the percentage holds rather than drop
        percents.compact.should eq [12, 50, 50, 99, 100]
        progress = last.should_not be_nil
        progress.size.should eq 4000
        progress.size_known?.should be_true
        progress.finished?.should be_true
        progress.status.should start_with "Status: Downloaded newer image"

        expect_raises(Docker::Error, "manifest unknown") { docker.pull("stakach/broken") { } }
      end
    end

    it "removes old images unless a container uses them" do
      with_fake_docker do |docker, requests|
        dangling = docker.dangling_images
        URI.decode_www_form(requests.last).should contain %("dangling":["true"])
        dangling.map(&.id).should eq ["sha256:old", "sha256:used", "sha256:other"]
        docker.remove_image("sha256:old").should be_true
        docker.remove_image("sha256:used").should be_false
      end
    end
  end
end
