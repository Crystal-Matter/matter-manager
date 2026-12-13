require "json"

module App
  # Whether there's a newer image of the manager itself. The manager can't
  # replace its own container, so it says how to update it on the server.
  class ManagerUpdate
    Log = App::Log.for("updates")

    INSTALL_SCRIPT = "https://raw.githubusercontent.com/Crystal-Matter/matter-manager/main/scripts/install.sh"
    # the folder install.sh uses when INSTALL_DIR isn't set
    DEFAULT_DIRECTORY = "~/matter-manager"
    # Compose records the folder it was run from on the containers it creates
    WORKING_DIR_LABEL = "com.docker.compose.project.working_dir"

    @[JSON::Serializable::Options(emit_nulls: true)]
    struct Status
      include JSON::Serializable

      getter version : String
      # the image the manager runs, nil when it isn't running in a container
      getter image : String?
      # the folder on the server the manager was installed in, from Compose
      getter directory : String?
      # nil until the first check
      getter update : UpdateStatus?
      # the commands that update the manager, run on the server
      getter commands : Array(String)

      def initialize(@image, @directory, @update, @commands, @version = VERSION)
      end
    end

    getter status : Status

    def initialize(@docker : Docker, @mountinfo : String = "/proc/self/mountinfo")
      @status = Status.new(nil, nil, nil, ManagerUpdate.commands(nil))
    end

    # Compares the image the manager runs with the newest in its registry
    def check : Status
      container = own_container
      unless container
        @status = Status.new(nil, nil, UpdateStatus.new(error: "The manager isn't running in a container this host's Docker knows",
          checked_at: Time.utc), ManagerUpdate.commands(nil))
        return @status
      end

      image = container.config.image
      directory = container.config.labels[WORKING_DIR_LABEL]?
      local = @docker.image?(image)
      problem = nil
      latest = begin
        @docker.registry_digest(image)
      rescue error : Docker::Error
        problem = "Couldn't check #{image}: #{error.message}"
        nil
      end
      update = UpdateStatus.decide(Docker.repository(image), local, latest, container.image_id, nil, nil, problem)
      Log.info { "the manager has an update: #{update.reasons.join(", ")}" } if update.available?
      @status = Status.new(image, directory, update, ManagerUpdate.commands(directory))
    rescue error : Docker::Error | IO::Error
      @status = Status.new(@status.image, @status.directory,
        UpdateStatus.new(error: "Couldn't check the manager: #{error.message}", checked_at: Time.utc), @status.commands)
    end

    # The commands that update the manager: install.sh downloads the newest
    # compose file and image, keeps the settings in .env and restarts it
    def self.commands(directory : String?) : Array(String)
      folder = directory ? ManagerUpdate.quote(directory) : DEFAULT_DIRECTORY
      install_dir = directory ? "INSTALL_DIR=#{folder} " : ""
      [
        "cd #{folder}",
        "curl -fsSLO #{INSTALL_SCRIPT}",
        "#{install_dir}sh install.sh",
      ]
    end

    # A path as a shell word
    def self.quote(path : String) : String
      return path if path.matches?(/\A[\w.\/@:+-]+\z/)
      "'#{path.gsub("'", %('\\''))}'"
    end

    # The ID of the container this process runs in. Docker bind mounts the
    # container's hostname, hosts and resolv.conf from its own folder, which
    # names the container, and that holds with host networking too.
    def self.container_id(mountinfo : String) : String?
      mountinfo.scan(%r{/containers/([0-9a-f]{64})/}).first?.try(&.[1])
    end

    private def own_container : Docker::Details?
      id = File.read(@mountinfo).try { |text| ManagerUpdate.container_id(text) } if File.exists?(@mountinfo)
      id ||= ENV["HOSTNAME"]?.presence
      return unless id
      @docker.inspect?(id)
    end
  end
end
