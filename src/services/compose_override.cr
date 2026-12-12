module App
  # A compose file the manager layers over a bridge's own, for settings that are
  # the host's choice rather than the bridge's. Today that's logging:
  #
  # - BRIDGE_LOG_DRIVER=journald keeps every bridge's output in the journal, which
  #   lives in RAM when journald is set to volatile storage.
  # - Without it, a bridge whose compose service sets no logging gets the 5 MB
  #   `local` cap, instead of Docker's default unbounded json-file log.
  module ComposeOverride
    Log = App::Log.for("compose")

    # Drivers that keep logs on local disk get the same 5 MB cap bridges set
    CAPPED_DRIVERS = {"local", "json-file"}
    DEFAULT_CAP    = {"max-size" => "2500k", "max-file" => "2"}

    # "key=value,key=value", as BRIDGE_LOG_OPTIONS gives them
    def self.parse_options(text : String?) : Hash(String, String)
      options = {} of String => String
      (text || "").split(',').each do |pair|
        key, separator, value = pair.partition('=')
        key = key.strip
        next if key.empty?
        raise ArgumentError.new("BRIDGE_LOG_OPTIONS entry #{pair.strip} must be key=value") if separator.empty?
        options[key] = value.strip
      end
      options
    end

    # The driver to apply, nil to leave each bridge's own logging settings alone
    def self.driver(value : String? = ENV["BRIDGE_LOG_DRIVER"]?) : String?
      driver = value.try(&.strip.presence)
      return unless driver
      if driver == "none"
        # the manager reads pairing codes and the Logs tab back through Docker
        Log.error { "BRIDGE_LOG_DRIVER=none is ignored, the manager needs to read bridge logs" }
        return
      end
      driver
    end

    # Whether the bridge's compose file sets logging for its service. Unreadable
    # files count as setting it, so the manager never overrides on a guess.
    def self.sets_logging?(compose_yaml : String, service : String) : Bool
      services = YAML.parse(compose_yaml)["services"]?.try(&.as_h?)
      definition = services.try(&.[YAML::Any.new(service)]?).try(&.as_h?)
      return true unless definition
      definition.has_key?(YAML::Any.new("logging"))
    rescue YAML::ParseException
      true
    end

    # The override for a bridge's compose service, nil when there's nothing to override
    def self.content(service : String, bridge_id : String, driver : String?, options : Hash(String, String),
                     bridge_sets_logging : Bool = true) : String?
      reason = "BRIDGE_LOG_DRIVER"
      unless driver
        return if bridge_sets_logging
        # the bridge left logging to Docker, which doesn't limit it by default
        driver = "local"
        options = DEFAULT_CAP
        reason = "a bridge without logging settings, it caps them at 5 MB"
      end
      options = options.dup
      if options.empty?
        options.merge!(DEFAULT_CAP) if CAPPED_DRIVERS.includes?(driver)
        # journald and syslog entries are easier to find tagged with the bridge
        options["tag"] = bridge_id if {"journald", "syslog"}.includes?(driver)
      end

      String.build do |yaml|
        yaml << "# Written by matter-manager for " << reason << ", it's replaced on every start\n"
        yaml << "services:\n"
        yaml << "  " << service.to_json << ":\n"
        # !override replaces the bridge's logging block instead of merging into it,
        # a driver rejects options it doesn't know
        yaml << "    logging: !override\n"
        yaml << "      driver: " << driver.to_json << "\n"
        unless options.empty?
          yaml << "      options:\n"
          options.each { |key, value| yaml << "        " << key.to_json << ": " << value.to_json << "\n" }
        end
      end
    end
  end
end
