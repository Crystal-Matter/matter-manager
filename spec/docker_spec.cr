require "./spec_helper"

# A fake Docker Engine on a UNIX socket, answering the requests the manager makes
private def with_fake_docker(&)
  path = File.join(SPEC_HOME, "fake-#{Random::Secure.hex(4)}.sock")
  requests = [] of String
  server = HTTP::Server.new do |context|
    requests << "#{context.request.method} #{context.request.resource}"
    case context.request.path
    when "/_ping"
      context.response.headers["API-Version"] = "1.52"
      context.response.print "OK"
    when "/v1.47/containers/json"
      context.response.content_type = "application/json"
      context.response.print [{
        Id: "abc123def4567890", Names: ["/daikin"], Image: "stakach/daikin_ac-matter:latest",
        State: "running", Status: "Up 2 minutes", Labels: {"com.docker.compose.service" => "daikin_ac-matter"},
      }].to_json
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
  end
end
