require "json"

module App
  # Whether there's a newer image of the manager itself, and updating to it.
  #
  # A container can't recreate itself: Compose stops it before it creates the
  # new one, which would stop Compose too. So the manager downloads the new
  # image, then starts a helper container from it that runs `docker compose up`
  # for the manager's own project. The helper outlives the manager's container,
  # and the next manager removes it.
  class ManagerUpdate
    Log = App::Log.for("updates")

    INSTALL_SCRIPT = "https://raw.githubusercontent.com/Crystal-Matter/matter-manager/main/scripts/install.sh"
    # the folder install.sh uses when INSTALL_DIR isn't set
    DEFAULT_DIRECTORY = "~/matter-manager"
    # Compose records the project a container belongs to in its labels
    WORKING_DIR_LABEL  = "com.docker.compose.project.working_dir"
    PROJECT_LABEL      = "com.docker.compose.project"
    SERVICE_LABEL      = "com.docker.compose.service"
    CONFIG_FILES_LABEL = "com.docker.compose.project.config_files"

    HELPER_NAME = "matter-manager-update"
    # the image replaced by an update, removed once nothing runs it
    STALE_IMAGE_SETTING = "manager_stale_image"
    # how long the helper has to stop this container
    RESTART_TIMEOUT = 3.minutes

    class Unavailable < Exception
    end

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
      # true when the manager can update itself: it runs in a container that
      # Compose started
      getter? can_update : Bool
      # how far an update has got, while one runs
      getter progress : UpdateProgress?
      # why the last update didn't finish
      getter error : String?
      # the commands that update the manager by hand, run on the server
      getter commands : Array(String)

      def initialize(@image, @directory, @update, @can_update, @progress, @error, @commands, @version = VERSION)
      end
    end

    getter? updating = false
    # called when the status changes, so it can be published
    property on_change : Proc(Nil)? = nil

    @image : String? = nil
    @directory : String? = nil
    @update : UpdateStatus? = nil
    @can_update = false
    @progress : UpdateProgress? = nil
    @error : String? = nil
    @lock = Mutex.new

    def initialize(@docker : Docker, @mountinfo : String = "/proc/self/mountinfo", @restart_timeout : Time::Span = RESTART_TIMEOUT)
    end

    def status : Status
      Status.new(@image, @directory, @update, @can_update, @progress, @error, ManagerUpdate.commands(@directory))
    end

    # Compares the image the manager runs with the newest in its registry
    def check : Status
      container = own_container
      unless container
        @image = @directory = nil
        @can_update = false
        @update = UpdateStatus.new(error: "The manager isn't running in a container this host's Docker knows", checked_at: Time.utc)
        return status
      end

      tidy unless updating?
      image = container.config.image
      @image = image
      @directory = container.config.labels[WORKING_DIR_LABEL]?
      @can_update = !@directory.nil?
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
      @update = update
      status
    rescue error : Docker::Error | IO::Error
      @update = UpdateStatus.new(error: "Couldn't check the manager: #{error.message}", checked_at: Time.utc)
      status
    end

    # Updates the manager: downloads its image and has a helper container
    # recreate the manager's own. Returns once the update has started, or when
    # `wait` is true once it's over, which only happens when it didn't work:
    # an update that works stops this process.
    def apply(wait : Bool = false) : Nil
      @lock.synchronize do
        raise Unavailable.new("the manager is already updating") if @updating
        @updating = true
      end
      if wait
        run
      else
        spawn(name: "manager update") { run }
      end
    end

    private def run : Nil
      @error = nil
      container = own_container || raise Unavailable.new("The manager isn't running in a container this host's Docker knows")
      image = container.config.image
      helper = ManagerUpdate.helper(container)

      pull(image)
      if @docker.image?(image).try(&.id) == container.image_id
        Log.info { "the manager already runs the newest #{image}" }
        return
      end

      step("Restarting the manager")
      Setting[STALE_IMAGE_SETTING] = container.image_id
      @docker.remove_container(HELPER_NAME)
      id = @docker.create_container(HELPER_NAME, helper)
      @docker.start(id)
      Log.info { "updating the manager, #{HELPER_NAME} recreates its container" }

      # Compose stops this container. Still being here means the helper failed.
      deadline = Time.instant + @restart_timeout
      while Time.instant < deadline
        sleep({2.seconds, @restart_timeout}.min)
        break unless @docker.inspect?(id).try(&.state.running?)
      end
      raise Unavailable.new(helper_failure(id) || "The manager wasn't restarted. Update it on the server instead")
    rescue error : Unavailable | Docker::Error | IO::Error
      @error = error.message
      Log.error { "the manager's update failed: #{error.message}" }
    ensure
      @progress = nil
      @updating = false
      begin
        check
      rescue error
        Log.warn(exception: error) { "the manager's update check failed" }
      end
      changed
    end

    # What the helper container is made from: the manager's image, user and
    # groups, with the Docker socket and the folder the manager was installed
    # in. It runs Compose with a clean environment, as the image's own
    # variables, MANAGER_HOME say, would override the ones in `.env`.
    def self.helper(container : Docker::Details)
      labels = container.config.labels
      directory = labels[WORKING_DIR_LABEL]? || raise Unavailable.new("The manager wasn't started with docker compose, update it on the server instead")
      files = labels[CONFIG_FILES_LABEL]?.try(&.split(',').map(&.strip).reject(&.empty?)) || [] of String
      socket = container.mounts.find(&.destination.==(DOCKER_SOCKET)).try(&.source).presence || DOCKER_SOCKET

      command = ["env", "-i", "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin", "HOME=/tmp", "DOCKER_CONFIG=/tmp/.docker",
                 "docker", "compose", "--project-directory", directory]
      labels[PROJECT_LABEL]?.try { |project| command << "--project-name" << project }
      files.each { |file| command << "--file" << file }
      command << "up" << "--detach" << "--no-build"
      labels[SERVICE_LABEL]?.try { |service| command << service }

      # compose files kept outside the folder need their own folders too
      folders = ([directory] + files.map { |file| File.dirname(file) }).uniq!
      folders.reject! { |folder| folder != directory && folder.starts_with?("#{directory.rstrip('/')}/") }
      {
        Image:      container.config.image,
        Entrypoint: command,
        Cmd:        [] of String,
        WorkingDir: directory,
        User:       container.config.user,
        HostConfig: {
          Binds:       ["#{socket}:/var/run/docker.sock"] + folders.map { |folder| "#{folder}:#{folder}:ro" },
          GroupAdd:    container.host_config.try(&.group_add) || [] of String,
          NetworkMode: "none",
        },
      }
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

    # Clears up after an update: the helper container, reporting why it failed
    # if it did, and the image the update replaced
    private def tidy : Nil
      if helper = @docker.inspect?(HELPER_NAME)
        unless helper.state.running?
          @error = helper_failure(helper.id) if helper.state.exit_code != 0
          @docker.remove_container(helper.id)
        end
      end
      if stale = Setting[STALE_IMAGE_SETTING]?
        # false while a container still uses it, as after an update that failed
        Setting[STALE_IMAGE_SETTING] = nil if @docker.remove_image(stale)
      end
    rescue error : Docker::Error
      Log.warn { "couldn't clear up after the manager's update: #{error.message}" }
    end

    # Why the helper failed, from the end of its output. nil when it worked.
    private def helper_failure(id : String) : String?
      details = @docker.inspect?(id) || return
      return if details.state.running? || details.state.exit_code == 0
      output = @docker.logs(id, tail: 6).map(&.text).reject(&.blank?).join('\n')
      "docker compose couldn't recreate the manager#{output.empty? ? "" : ":\n#{output}"}"
    rescue Docker::Error
      "docker compose couldn't recreate the manager"
    end

    private def pull(image : String) : Nil
      step("Downloading #{image}")
      last = Time.instant
      @docker.pull(image) do |progress|
        now = Time.instant
        next if now - last < 250.milliseconds
        last = now
        detail = if progress.size.zero?
                   progress.status
                 elsif progress.size_known?
                   "#{Bridge.megabytes(progress.downloaded)} of #{Bridge.megabytes(progress.size)}"
                 else
                   "#{Bridge.megabytes(progress.downloaded)} downloaded"
                 end
        step("Downloading #{image}", progress.percent, detail)
      end
    end

    private def step(name : String, percent : Int32? = nil, detail : String? = nil) : Nil
      @progress = UpdateProgress.new(name, percent, detail)
      changed
    end

    private def changed : Nil
      @on_change.try &.call
    end

    private def own_container : Docker::Details?
      id = File.read(@mountinfo).try { |text| ManagerUpdate.container_id(text) } if File.exists?(@mountinfo)
      id ||= ENV["HOSTNAME"]?.presence
      return unless id
      @docker.inspect?(id)
    end
  end
end
