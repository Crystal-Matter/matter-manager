require "yaml"
require "json"

module App
  # `matter-bridge.yml`, at the root of a bridge repository, describes how the
  # manager installs and configures the bridge. See docs/bridge-development.md
  class Manifest
    include YAML::Serializable
    include JSON::Serializable

    FILE = "matter-bridge.yml"

    class ConfigFile
      include YAML::Serializable
      include JSON::Serializable

      # where the bridge reads its configuration, relative to the repository
      getter file : String = "config.yaml"
      # a starting configuration, copied to `file` when the bridge is installed
      getter example : String? = nil
      # a JSON Schema for the configuration, it drives the form in the UI
      getter schema : String? = nil

      def initialize(@file = "config.yaml", @example = nil, @schema = nil)
      end
    end

    # a setting passed to the bridge as an environment variable, through `.env`
    class EnvSetting
      include YAML::Serializable
      include JSON::Serializable

      getter name : String
      getter description : String? = nil
      getter? secret : Bool = false
      getter? required : Bool = false
      getter default : String? = nil
    end

    class MatterSettings
      include YAML::Serializable
      include JSON::Serializable

      # the environment variable the compose file reads the Matter port from
      getter port_env : String = "MATTER_PORT"
      getter default_port : Int32 = 5540

      def initialize(@port_env = "MATTER_PORT", @default_port = 5540)
      end
    end

    getter name : String
    getter title : String? = nil
    getter description : String? = nil
    # the pre-built image, the manager never builds images
    getter image : String
    getter compose : String = "docker-compose.yml"
    # the compose service that runs the bridge
    getter service : String
    getter config : ConfigFile? = nil
    getter env : Array(EnvSetting) = [] of EnvSetting
    # a directory the bridge keeps its Matter state in, created before the first start
    getter storage : String? = nil
    getter matter : MatterSettings = MatterSettings.new

    def initialize(@name, @image, @service, @title = nil, @description = nil, @config = nil, @storage = nil)
    end

    def display_name : String
      title || name
    end

    class Invalid < Exception
    end

    NAME_FORMAT = /\A[a-z0-9][a-z0-9_.-]{0,62}\z/

    # Reads and checks the manifest of a checked out repository, raising `Invalid`
    # with every problem found
    def self.load(directory : String) : Manifest
      path = File.join(directory, FILE)
      raise Invalid.new("#{FILE} is missing, the repository isn't a compatible Matter bridge") unless File.file?(path)
      manifest = begin
        from_yaml(File.read(path))
      rescue error : YAML::ParseException
        raise Invalid.new("#{FILE} is invalid: #{error.message}")
      end
      problems = manifest.problems(directory)
      raise Invalid.new(problems.join("; ")) unless problems.empty?
      manifest
    end

    # Problems that stop the bridge from being installed
    def problems(directory : String) : Array(String)
      problems = [] of String
      problems << "name must be lower case letters, digits, '.', '_' or '-'" unless NAME_FORMAT.matches?(name)
      problems << "image must name a pre-built image" if image.blank?
      [compose, config.try(&.file), config.try(&.example), config.try(&.schema), storage].compact.each do |relative|
        problems << "#{relative} must be a path inside the repository" unless inside?(directory, relative)
      end
      config.try do |settings|
        if (example = settings.example) && !File.file?(File.join(directory, example))
          problems << "config example #{example} doesn't exist"
        end
        if (schema = settings.schema) && !File.file?(File.join(directory, schema))
          problems << "config schema #{schema} doesn't exist"
        end
      end
      problems.concat compose_problems(directory)
      problems
    end

    private def compose_problems(directory : String) : Array(String)
      path = File.join(directory, compose)
      return ["#{compose} doesn't exist"] unless File.file?(path)
      services = YAML.parse(File.read(path))["services"]?.try(&.as_h?)
      return ["#{compose} has no services"] unless services
      definition = services[YAML::Any.new(service)]?.try(&.as_h?)
      return ["#{compose} has no #{service} service"] unless definition

      problems = [] of String
      services.each do |name, value|
        spec = value.as_h? || next
        if spec[YAML::Any.new("build")]? && !spec[YAML::Any.new("image")]?
          problems << "service #{name} must use a pre-built image, the manager never builds images"
        end
      end
      problems
    rescue error : YAML::ParseException
      ["#{compose} is invalid: #{error.message}"]
    end

    private def inside?(directory : String, relative : String) : Bool
      return false if relative.starts_with?('/') || relative.split('/').includes?("..")
      Path[directory].join(relative).normalize.to_s.starts_with?(Path[directory].normalize.to_s)
    end
  end
end
