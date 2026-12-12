require "json"
require "yaml"

module App
  # A bridge's settings: its configuration file and the environment variables its
  # manifest declares, which are kept in the bridge's `.env`
  struct BridgeConfig
    # the settings as the API reads and writes them
    struct Document
      include JSON::Serializable

      # the configuration file's name, nil when the bridge has no configuration file
      getter file : String?
      # the configuration file's text, comments included
      getter yaml : String?
      # the configuration as JSON, for forms
      getter values : JSON::Any?
      # the JSON Schema the configuration must match
      getter schema : JSON::Any?
      # environment settings declared by the manifest
      getter env : Hash(String, String)
      getter env_settings : Array(Manifest::EnvSetting)
      # true when the values come from the example because nothing was saved yet
      getter? example : Bool
      getter problems : Array(String)

      def initialize(@file, @yaml, @values, @schema, @env, @env_settings, @example, @problems)
      end
    end

    # a change: `yaml` replaces the configuration file's text, or `values` replaces
    # its content (comments are lost). `env` sets environment settings.
    struct Change
      include JSON::Serializable

      getter yaml : String? = nil
      getter values : JSON::Any? = nil
      getter env : Hash(String, String)? = nil

      def initialize(@yaml = nil, @values = nil, @env = nil)
      end
    end

    class Invalid < Exception
      getter problems : Array(String)

      def initialize(@problems : Array(String))
        super(@problems.join("; "))
      end
    end

    def initialize(@bridge : Bridge)
    end

    def manifest : Manifest
      @bridge.manifest!
    end

    def config_path : String?
      manifest.config.try { |config| File.join(@bridge.directory, config.file) }
    end

    def schema : JSONSchema?
      path = manifest.config.try(&.schema).try { |file| File.join(@bridge.directory, file) }
      path && File.file?(path) ? JSONSchema.parse(File.read(path)) : nil
    end

    def env_path : String
      File.join(@bridge.directory, ".env")
    end

    # The settings, with secrets masked unless `reveal` is true
    def document(reveal : Bool) : Document
      config = manifest.config
      yaml = nil
      example = false
      if config
        path = File.join(@bridge.directory, config.file)
        if File.file?(path)
          yaml = File.read(path)
        elsif (sample = config.example) && File.file?(File.join(@bridge.directory, sample))
          yaml = File.read(File.join(@bridge.directory, sample))
          example = true
        end
      end
      values = yaml.try { |text| BridgeConfig.to_json(text) rescue nil }
      schema = self.schema
      env = env_values
      unless reveal
        yaml = nil if schema.nil? || has_secret_schema?(schema)
        values = values.try { |content| schema ? schema.mask(content) : nil }
        manifest.env.each { |setting| env[setting.name] = JSONSchema::MASK if setting.secret? && env[setting.name]?.presence }
      end
      Document.new(config.try(&.file), yaml, values, schema.try(&.schema), env, manifest.env, example, problems)
    end

    # Problems that stop the bridge from starting
    def problems : Array(String)
      issues = [] of String
      if config = manifest.config
        path = File.join(@bridge.directory, config.file)
        if File.file?(path)
          issues.concat validate(File.read(path))
        else
          issues << "#{config.file} hasn't been written yet"
        end
      end
      env = env_values
      manifest.env.each do |setting|
        issues << "#{setting.name} is required" if setting.required? && env[setting.name]?.presence.nil?
      end
      issues
    end

    # Problems with a configuration file's text
    def validate(yaml : String) : Array(String)
      values = begin
        BridgeConfig.to_json(yaml)
      rescue error : YAML::ParseException
        return ["the configuration isn't valid YAML: #{error.message}"]
      end
      schema.try(&.validate(values)) || [] of String
    end

    # Saves a change, returning the problems found. Nothing is saved when there are
    # problems.
    def apply(change : Change) : Nil
      problems = [] of String
      text = nil
      if manifest.config
        if yaml = change.yaml
          text = yaml
        elsif values = change.values
          stored = config_path.try { |path| File.file?(path) ? BridgeConfig.to_json(File.read(path)) : nil }
          values = schema.try(&.unmask(values, stored || JSON::Any.new(nil))) || values
          text = YAML.dump(JSON.parse(values.to_json)).lchop("---\n")
        end
        problems.concat validate(text) if text
      elsif change.yaml || change.values
        problems << "this bridge has no configuration file, only environment settings"
      end

      env = nil
      if updates = change.env
        known = manifest.env.map(&.name)
        env = env_values
        updates.each do |name, value|
          unless known.includes?(name)
            problems << "#{name} isn't a setting of this bridge"
            next
          end
          next if value == JSONSchema::MASK
          if value.includes?('\n')
            problems << "#{name} can't span lines"
            next
          end
          env[name] = value
        end
      end
      raise Invalid.new(problems) unless problems.empty?

      if text && (path = config_path)
        BridgeConfig.write_atomically(path, text)
      end
      if env
        @bridge.manager.write_env(@bridge, env)
      end
    end

    # values of the manifest's environment settings, from `.env` or their defaults
    def env_values : Hash(String, String)
      saved = BridgeConfig.read_env(env_path)
      manifest.env.to_h { |setting| {setting.name, saved[setting.name]? || setting.default || ""} }
    end

    private def has_secret_schema?(schema : JSONSchema) : Bool
      schema.schema.to_json.includes?(%("x-secret":true))
    end

    def self.to_json(yaml : String) : JSON::Any
      parsed = YAML.parse(yaml)
      raw = parsed.raw
      raw.nil? ? JSON::Any.new({} of String => JSON::Any) : JSON.parse(parsed.to_json)
    end

    def self.read_env(path : String) : Hash(String, String)
      env = {} of String => String
      return env unless File.file?(path)
      File.each_line(path) do |line|
        line = line.strip
        next if line.empty? || line.starts_with?('#')
        key, separator, value = line.partition('=')
        next if separator.empty?
        value = value.strip
        if value.size >= 2 && ((value.starts_with?('"') && value.ends_with?('"')) || (value.starts_with?('\'') && value.ends_with?('\'')))
          value = value[1..-2]
        end
        env[key.strip] = value
      end
      env
    end

    def self.write_atomically(path : String, content : String) : Nil
      temporary = "#{path}.#{Random::Secure.hex(4)}.tmp"
      File.write(temporary, content, perm: 0o640)
      File.rename(temporary, path)
    end
  end
end
