require "./spec_helper"

COMPOSE = <<-YAML
  services:
    daikin_ac-matter:
      image: stakach/daikin_ac-matter:latest
      network_mode: host
  YAML

MANIFEST = <<-YAML
  name: daikin_ac-matter
  title: Daikin air conditioners
  image: stakach/daikin_ac-matter:latest
  service: daikin_ac-matter
  config:
    file: config.yaml
    example: config.example.yaml
    schema: config.schema.json
  env:
    - name: TZ
      default: UTC
  storage: matter-data
  matter:
    default_port: 5541
  YAML

module App
  describe Manifest do
    it "loads a compatible repository" do
      SpecSupport.repository({
        "matter-bridge.yml"   => MANIFEST,
        "docker-compose.yml"  => COMPOSE,
        "config.example.yaml" => "air_conditioner: []\n",
        "config.schema.json"  => "{}",
      }) do |directory|
        manifest = Manifest.load(directory)
        manifest.display_name.should eq "Daikin air conditioners"
        manifest.compose.should eq "docker-compose.yml"
        manifest.matter.port_env.should eq "MATTER_PORT"
        manifest.matter.default_port.should eq 5541
        manifest.env.first.default.should eq "UTC"
      end
    end

    it "refuses a repository without a manifest" do
      SpecSupport.repository({"docker-compose.yml" => COMPOSE}) do |directory|
        expect_raises(Manifest::Invalid, "isn't a compatible Matter bridge") { Manifest.load(directory) }
      end
    end

    it "lists every problem" do
      manifest = <<-YAML
        name: Daikin AC
        image: stakach/daikin_ac-matter:latest
        service: bridge
        config:
          file: ../../etc/passwd
          example: config.example.yaml
        YAML
      compose = <<-YAML
        services:
          bridge:
            build: .
        YAML
      SpecSupport.repository({"matter-bridge.yml" => manifest, "docker-compose.yml" => compose}) do |directory|
        error = expect_raises(Manifest::Invalid) { Manifest.load(directory) }
        error.message.to_s.split("; ").should eq [
          "name must be lower case letters, digits, '.', '_' or '-'",
          "../../etc/passwd must be a path inside the repository",
          "config example config.example.yaml doesn't exist",
          "service bridge must use a pre-built image, the manager never builds images",
        ]
      end
    end
  end
end
