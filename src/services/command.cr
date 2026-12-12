module App
  # Runs the docker compose and git command line tools
  module Command
    Log = App::Log.for("command")

    record Result, command : String, success : Bool, output : String do
      def check! : Result
        raise Failed.new(self) unless success
        self
      end
    end

    class Failed < Exception
      getter result : Result

      def initialize(@result : Result)
        last = @result.output.lines.reject(&.blank?).last(6).join('\n')
        super("#{@result.command} failed#{last.empty? ? "" : ":\n#{last}"}")
      end
    end

    def self.run(program : String, args : Array(String), chdir : String? = nil, env : Hash(String, String)? = nil,
                 clear_env : Bool = false) : Result
      command = ([program] + args).join(' ')
      Log.debug { "running #{command}#{chdir ? " in #{chdir}" : ""}" }
      output = IO::Memory.new
      begin
        status = Process.run(program, args, chdir: chdir, env: env, clear_env: clear_env, output: output, error: output, input: Process::Redirect::Close)
        Result.new(command, status.success?, output.to_s)
      rescue error : File::NotFoundError | IO::Error
        Result.new(command, false, error.message || "couldn't run #{program}")
      end
    end

    # git, never prompting for credentials
    def self.git(args : Array(String), chdir : String? = nil) : Result
      run(GIT_BIN, args, chdir, {"GIT_TERMINAL_PROMPT" => "0", "GIT_ASKPASS" => "true"})
    end

    # what docker compose needs from the manager's environment
    COMPOSE_ENV = {"PATH", "HOME", "DOCKER_HOST", "DOCKER_CONFIG", "DOCKER_CONTEXT", "DOCKER_CERT_PATH", "DOCKER_TLS_VERIFY", "TZ"}

    # docker compose for a bridge checkout, using its `.env`. The manager's own
    # environment would override `.env` (its LOG_LEVEL, say), so only what compose
    # itself needs is passed on.
    # Later files override earlier ones, like the manager's ComposeOverride.
    def self.compose(directory : String, files : Array(String), args : Array(String)) : Result
      env = COMPOSE_ENV.each_with_object({} of String => String) { |name, vars| ENV[name]?.try { |value| vars[name] = value } }
      file_args = files.flat_map { |file| ["-f", File.expand_path(file, directory)] }
      run(DOCKER_BIN, ["compose", "--project-directory", directory] + file_args + args, directory, env, clear_env: true)
    end
  end
end
