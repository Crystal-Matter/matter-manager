require "./spec_helper"

module App
  describe "installing a bridge" do
    client = AC::SpecHelper.client
    _admin, token = SpecSupport.user("installer", User::Role::Admin)
    headers = SpecSupport.headers(token)

    # a git repository on disk, standing in for GitHub
    origin = File.join(SPEC_HOME, "origin", "daikin_ac-matter")
    Dir.mkdir_p(origin)
    File.write(File.join(origin, "matter-bridge.yml"), MANIFEST)
    File.write(File.join(origin, "docker-compose.yml"), COMPOSE)
    File.write(File.join(origin, "config.example.yaml"), "# one unit\nair_conditioner:\n  - host: 192.0.2.10\n    key: \"0123456789012\"\n")
    File.write(File.join(origin, "config.schema.json"), <<-JSON)
      {"type": "object", "properties": {"air_conditioner": {"type": "array", "items": {"type": "object", "required": ["host"],
        "properties": {"host": {"type": "string"}, "key": {"type": "string", "x-secret": true}}}}}}
      JSON
    git = ->(args : Array(String)) { Process.run("git", args, chdir: origin).success?.should be_true }
    git.call(["init", "--quiet", "--initial-branch=main"])
    git.call(["add", "."])
    git.call(["-c", "user.name=spec", "-c", "user.email=spec@example.com", "commit", "--quiet", "-m", "bridge"])

    it "clones the repository, assigns a port and copies the example configuration" do
      response = client.post("/api/bridges", headers: headers, body: {repository: "file://#{origin}"}.to_json)
      response.status_code.should eq 201
      status = JSON.parse(response.body)
      status["id"].should eq "daikin_ac-matter"
      status["port"].should eq 5541

      checkout = File.join(BRIDGES_PATH, "daikin_ac-matter")
      File.read(File.join(checkout, "config.yaml")).should start_with "# one unit"
      Dir.exists?(File.join(checkout, "matter-data")).should be_true
      env = File.read(File.join(checkout, ".env"))
      env.should contain "COMPOSE_PROJECT_NAME=mm-daikin_ac-matter"
      env.should contain "MATTER_PORT=5541"
      env.should contain "TZ=UTC"
    end

    it "refuses the same repository twice" do
      response = client.post("/api/bridges", headers: headers, body: {repository: "file://#{origin}"}.to_json)
      response.status_code.should eq 409
    end

    it "hides secrets from viewers" do
      _viewer, viewer_token = SpecSupport.user("config-viewer", User::Role::Viewer)
      response = client.get("/api/bridges/daikin_ac-matter/config", headers: SpecSupport.headers(viewer_token))
      response.status_code.should eq 200
      document = JSON.parse(response.body)
      document["values"]["air_conditioner"][0]["key"].should eq JSONSchema::MASK
      document["yaml"]?.should be_nil

      admin_view = JSON.parse(client.get("/api/bridges/daikin_ac-matter/config", headers: headers).body)
      admin_view["values"]["air_conditioner"][0]["key"].should eq "0123456789012"
    end

    it "validates and saves configuration, keeping masked secrets" do
      invalid = client.post("/api/bridges/daikin_ac-matter/config/validate", headers: headers,
        body: {yaml: "air_conditioner:\n  - key: 1\n"}.to_json)
      problems = JSON.parse(invalid.body)["problems"].as_a.map(&.as_s)
      problems.should contain "$.air_conditioner[0].host: is required"

      values = {air_conditioner: [{host: "192.0.2.20", key: JSONSchema::MASK}]}
      response = client.put("/api/bridges/daikin_ac-matter/config", headers: headers, body: {values: values}.to_json)
      response.status_code.should eq 200
      saved = YAML.parse(File.read(File.join(BRIDGES_PATH, "daikin_ac-matter", "config.yaml")))
      saved["air_conditioner"][0]["host"].should eq "192.0.2.20"
      saved["air_conditioner"][0]["key"].should eq "0123456789012"
    end

    it "lists the bridge" do
      bridges = JSON.parse(client.get("/api/bridges", headers: headers).body).as_a
      bridges.map(&.["id"].as_s).should eq ["daikin_ac-matter"]
    end
  end
end
