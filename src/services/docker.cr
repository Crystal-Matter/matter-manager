require "http/client"
require "socket"
require "json"
require "uri"

module App
  # A small Docker Engine API client that talks to the daemon over its UNIX socket.
  # Every request opens its own connection, so streams (logs, events) never block
  # other requests.
  class Docker
    Log = App::Log.for("docker")

    # The newest API version the manager is written against. Older daemons are
    # spoken to in their own version, newer ones in this one.
    API_VERSION = "1.47"

    class Error < Exception
      getter status : Int32

      def initialize(message : String, @status : Int32 = 500)
        super(message)
      end
    end

    # a container, as `GET /containers/json` lists it
    struct Summary
      include JSON::Serializable

      @[JSON::Field(key: "Id")]
      getter id : String
      @[JSON::Field(key: "Names")]
      getter names : Array(String)
      @[JSON::Field(key: "Image")]
      getter image : String
      @[JSON::Field(key: "State")]
      getter state : String
      @[JSON::Field(key: "Status")]
      getter status : String
      @[JSON::Field(key: "Labels")]
      getter labels : Hash(String, String) = {} of String => String

      def name : String
        names.first?.try(&.lchop('/')) || id[0, 12]
      end
    end

    # the parts of `GET /containers/:id/json` the manager uses
    struct Details
      include JSON::Serializable

      struct State
        include JSON::Serializable

        @[JSON::Field(key: "Status")]
        getter status : String
        @[JSON::Field(key: "Running")]
        getter? running : Bool
        @[JSON::Field(key: "Restarting")]
        getter? restarting : Bool = false
        @[JSON::Field(key: "ExitCode")]
        getter exit_code : Int32 = 0
        @[JSON::Field(key: "Error")]
        getter error : String = ""
        @[JSON::Field(key: "StartedAt")]
        getter started_at : String = ""
        @[JSON::Field(key: "FinishedAt")]
        getter finished_at : String = ""
        @[JSON::Field(key: "Health")]
        getter health : JSON::Any? = nil
      end

      struct Config
        include JSON::Serializable

        @[JSON::Field(key: "Image")]
        getter image : String
        @[JSON::Field(key: "Tty")]
        getter? tty : Bool = false
        @[JSON::Field(key: "Labels")]
        getter labels : Hash(String, String) = {} of String => String
        # `uid:gid` the container runs as, empty for the image's own
        @[JSON::Field(key: "User")]
        getter user : String = ""
      end

      struct HostConfig
        include JSON::Serializable

        @[JSON::Field(key: "GroupAdd")]
        getter group_add : Array(String)? = nil
      end

      struct Mount
        include JSON::Serializable

        # the path on the host
        @[JSON::Field(key: "Source")]
        getter source : String = ""
        @[JSON::Field(key: "Destination")]
        getter destination : String = ""
      end

      @[JSON::Field(key: "HostConfig")]
      getter host_config : HostConfig? = nil
      @[JSON::Field(key: "Mounts")]
      getter mounts : Array(Mount) = [] of Mount

      @[JSON::Field(key: "Id")]
      getter id : String
      @[JSON::Field(key: "Name")]
      getter name : String
      @[JSON::Field(key: "Image")]
      getter image_id : String
      @[JSON::Field(key: "RestartCount")]
      getter restart_count : Int32 = 0
      @[JSON::Field(key: "State")]
      getter state : State
      @[JSON::Field(key: "Config")]
      getter config : Config
    end

    # the parts of `GET /images/:name/json` and `GET /images/json` the manager uses
    struct Image
      include JSON::Serializable

      @[JSON::Field(key: "Id")]
      getter id : String
      @[JSON::Field(key: "RepoTags")]
      getter repo_tags : Array(String)? = nil
      # `repository@sha256:...` for each registry digest the image was pulled at
      @[JSON::Field(key: "RepoDigests")]
      getter repo_digests : Array(String)? = nil

      # the registry digests this image was pulled at for a repository
      def digests_for(repository : String) : Array(String)
        (repo_digests || [] of String).compact_map do |entry|
          name, _, digest = entry.partition('@')
          digest if Docker.repository(name) == repository
        end
      end
    end

    # A pull's progress, combined from the progress of each layer. Layers
    # announce themselves first and give their size once they start downloading,
    # one after another on some image stores, so sizes not known yet are estimated
    # and the percentage never goes backwards.
    class PullProgress
      getter status : String = "Waiting"
      getter? finished = false
      @layers = {} of String => {Int64, Int64}
      # layers announced that haven't given their size yet
      @pending = Set(String).new
      @percent : Int32? = nil

      # applies one line of the pull's JSON stream
      def apply(event : JSON::Any) : Nil
        status = event["status"]?.try(&.as_s?) || return
        layer = event["id"]?.try(&.as_s?)
        # lines without a layer describe the whole pull, like "Status: Downloaded newer image"
        unless layer && event["progressDetail"]?
          @status = status
          @finished = true if status.starts_with?("Digest:") || status.starts_with?("Status:")
          update_percent
          return
        end
        detail = event["progressDetail"]
        case status
        when "Pulling fs layer", "Waiting"
          @pending << layer unless @layers.has_key?(layer)
        when "Already exists"
          @pending.delete(layer)
        when "Downloading"
          @status = "Downloading"
          if total = detail["total"]?.try(&.as_i64?)
            @layers[layer] = {detail["current"]?.try(&.as_i64?) || 0_i64, total}
            @pending.delete(layer)
          end
        when "Download complete", "Pull complete"
          @pending.delete(layer)
          if size = @layers[layer]?.try(&.[1])
            @layers[layer] = {size, size}
          end
        when "Extracting"
          @status = "Extracting"
        end
        update_percent
      end

      def downloaded : Int64
        @layers.values.sum(&.[0])
      end

      # the size of the layers whose size is known
      def size : Int64
        @layers.values.sum(&.[1])
      end

      # true once every layer still to download has given its size
      def size_known? : Bool
        @pending.empty?
      end

      # 0 to 100, or nil before any layer's size is known
      def percent : Int32?
        @percent
      end

      private def update_percent : Nil
        if @finished
          @percent = 100 if @percent || size > 0
          return
        end
        known = size
        return if known.zero?
        estimate = known + @pending.size * (known // @layers.size)
        value = ((downloaded * 100) // estimate).to_i.clamp(0, 99)
        @percent = {value, @percent || 0}.max
      end
    end

    # one line of container output
    record LogLine, stream : String, time : Time?, text : String do
      include JSON::Serializable
    end

    getter socket_path : String

    def initialize(@socket_path : String = DOCKER_SOCKET)
    end

    def available? : Bool
      with_client { |client, _socket| client.get("/_ping", headers: headers).success? }
    rescue
      false
    end

    @api : String? = nil

    # The versioned path prefix, negotiated once from the daemon's /_ping
    private def api : String
      @api ||= begin
        offered = with_client { |client, _socket| client.get("/_ping", headers: headers).headers["API-Version"]? }
        version = offered && Docker.older?(offered, API_VERSION) ? offered : API_VERSION
        "/v#{version}"
      end
    end

    def self.older?(version : String, than : String) : Bool
      parts = ->(text : String) { text.split('.').map { |part| part.to_i? || 0 } }
      (parts.call(version) <=> parts.call(than)) < 0
    end

    # containers created by a compose project, running or not
    def project_containers(project : String) : Array(Summary)
      filters = {"label" => ["com.docker.compose.project=#{project}"]}.to_json
      response = request("GET", "/containers/json?all=1&filters=#{URI.encode_www_form(filters)}")
      check!(response)
      Array(Summary).from_json(response.body)
    end

    def inspect?(id : String) : Details?
      response = request("GET", "/containers/#{id}/json")
      return if response.status_code == 404
      check!(response)
      Details.from_json(response.body)
    end

    def start(id : String) : Nil
      check!(request("POST", "/containers/#{id}/start"), allow: [304])
    end

    def stop(id : String, timeout : Int32 = 30) : Nil
      check!(request("POST", "/containers/#{id}/stop?t=#{timeout}"), allow: [304])
    end

    def restart(id : String, timeout : Int32 = 30) : Nil
      check!(request("POST", "/containers/#{id}/restart?t=#{timeout}"))
    end

    # Creates a container from Docker's own description of one, returning its ID
    def create_container(name : String, config) : String
      response = request("POST", "/containers/create?name=#{URI.encode_www_form(name)}", config.to_json)
      check!(response)
      JSON.parse(response.body)["Id"].as_s
    end

    # Removes a container, running or not. One that isn't there is fine.
    def remove_container(id : String) : Nil
      check!(request("DELETE", "/containers/#{id}?force=1"), allow: [404])
    end

    # A local image by name or ID, nil when the host doesn't have it
    def image?(name : String) : Image?
      response = request("GET", "/images/#{name}/json")
      return if response.status_code == 404
      check!(response)
      Image.from_json(response.body)
    end

    # The digest the registry has for an image reference, through the daemon so
    # it uses the daemon's registry settings
    def registry_digest(reference : String) : String
      response = request("GET", "/distribution/#{reference}/json")
      check!(response)
      JSON.parse(response.body)["Descriptor"]["digest"].as_s
    end

    # Pulls an image, yielding progress as layers download
    def pull(reference : String, & : PullProgress ->) : Nil
      name, tag = Docker.split_tag(reference)
      query = URI::Params.build do |params|
        params.add "fromImage", name
        params.add "tag", tag
      end
      progress = PullProgress.new
      with_client(read_timeout: 10.minutes) do |client, _socket|
        client.post("#{api}/images/create?#{query}", headers: headers) do |response|
          unless response.success?
            message = JSON.parse(response.body_io.gets_to_end)["message"]?.try(&.as_s?) rescue nil
            raise Error.new(message || "pull failed with #{response.status_code}", response.status_code)
          end
          response.body_io.each_line do |line|
            next if line.blank?
            event = JSON.parse(line)
            # a failure part way through still answers 200, the stream says why
            if message = event["error"]?.try(&.as_s?)
              raise Error.new(message, 500)
            end
            progress.apply(event)
            yield progress
          end
        end
      end
    end

    # Untagged images left behind when a newer image took their tag
    def dangling_images : Array(Image)
      filters = {"dangling" => ["true"]}.to_json
      response = request("GET", "/images/json?filters=#{URI.encode_www_form(filters)}")
      check!(response)
      Array(Image).from_json(response.body)
    end

    # Removes an image. Returns false when a container still uses it.
    def remove_image(id : String) : Bool
      response = request("DELETE", "/images/#{id}")
      return false if response.status_code == 409
      check!(response, allow: [404])
      true
    end

    # `stakach/daikin_ac-matter:latest` is `{"stakach/daikin_ac-matter", "latest"}`
    def self.split_tag(reference : String) : {String, String}
      name = reference.split('@', 2).first
      slash = name.rindex('/') || -1
      colon = name.rindex(':')
      if colon && colon > slash
        {name[0, colon], name[(colon + 1)..]}
      else
        {name, "latest"}
      end
    end

    # The repository of an image reference, written the way Docker Hub images are
    # listed: without the docker.io/ and library/ prefixes
    def self.repository(reference : String) : String
      name = split_tag(reference)[0]
      name = name.lchop("docker.io/").lchop("index.docker.io/").lchop("registry-1.docker.io/")
      name.lchop("library/")
    end

    # The container's recent output, oldest first
    def logs(id : String, tail : Int32 = 200, since : Time? = nil, tty : Bool = false) : Array(LogLine)
      lines = [] of LogLine
      stream_logs(id, tail: tail, since: since, follow: false, tty: tty) { |line| lines << line }
      lines
    end

    # Yields the container's output, following new output when `follow` is true.
    # Return from the block by raising or closing to stop following.
    # Closing `cancel` stops following.
    def stream_logs(id : String, tail : Int32 = 200, since : Time? = nil, follow : Bool = false, tty : Bool = false,
                    cancel : Channel(Nil)? = nil, &block : LogLine ->) : Nil
      query = URI::Params.build do |params|
        params.add "stdout", "1"
        params.add "stderr", "1"
        params.add "timestamps", "1"
        params.add "follow", follow ? "1" : "0"
        params.add "tail", tail.to_s
        params.add "since", since.to_unix.to_s if since
      end
      with_client(read_timeout: follow ? nil : 60.seconds) do |client, socket|
        if cancel
          spawn { cancel.receive?; socket.close unless socket.closed? }
        end
        client.get("#{api}/containers/#{id}/logs?#{query}", headers: headers) do |response|
          unless response.success?
            raise Error.new("logs failed: #{response.body_io.gets_to_end}", response.status_code)
          end
          if tty
            response.body_io.each_line { |line| block.call(parse_line("stdout", line)) }
          else
            Docker.demultiplex(response.body_io) { |stream, line| block.call(parse_line(stream, line)) }
          end
        end
      end
    end

    # Yields Docker events for containers, `{action, project, service, container}`
    def stream_events(&block : JSON::Any ->) : Nil
      filters = {"type" => ["container"]}.to_json
      with_client(read_timeout: nil) do |client, _socket|
        client.get("#{api}/events?filters=#{URI.encode_www_form(filters)}", headers: headers) do |response|
          raise Error.new("events failed", response.status_code) unless response.success?
          response.body_io.each_line do |line|
            next if line.blank?
            block.call(JSON.parse(line))
          end
        end
      end
    end

    # Splits the multiplexed stream of a container without a TTY: each frame has a
    # header of one stream byte (1 stdout, 2 stderr), three zero bytes and a big
    # endian UInt32 length.
    def self.demultiplex(io : IO, & : String, String ->) : Nil
      header = Bytes.new(8)
      pending = {"stdout" => IO::Memory.new, "stderr" => IO::Memory.new}
      loop do
        read = io.read_fully?(header)
        break unless read
        stream = header[0] == 2 ? "stderr" : "stdout"
        size = IO::ByteFormat::BigEndian.decode(UInt32, header[4, 4])
        payload = Bytes.new(size)
        io.read_fully(payload)
        buffer = pending[stream]
        buffer.write(payload)
        text = buffer.to_s
        lines = text.split('\n')
        rest = lines.pop
        buffer.clear
        buffer << rest
        lines.each { |line| yield stream, line }
      end
      pending.each do |stream, buffer|
        rest = buffer.to_s
        yield stream, rest unless rest.empty?
      end
    end

    private def parse_line(stream : String, line : String) : LogLine
      line = line.rchop('\r')
      stamp, _, text = line.partition(' ')
      time = Time::Format::RFC_3339.parse(stamp) rescue nil
      time ? LogLine.new(stream, time, text) : LogLine.new(stream, nil, line)
    end

    private def headers : HTTP::Headers
      HTTP::Headers{"Host" => "docker", "Content-Type" => "application/json"}
    end

    private def request(method : String, path : String, body : String? = nil) : HTTP::Client::Response
      with_client { |client, _socket| client.exec(method, "#{api}#{path}", headers: headers, body: body) }
    end

    private def with_client(read_timeout : Time::Span? = 60.seconds, &)
      socket = UNIXSocket.new(@socket_path)
      socket.read_timeout = read_timeout if read_timeout
      client = HTTP::Client.new(socket)
      begin
        yield client, socket
      ensure
        client.close
        socket.close unless socket.closed?
      end
    rescue error : Socket::ConnectError | File::NotFoundError | File::AccessDeniedError
      raise Error.new("can't reach Docker at #{@socket_path}: #{error.message}", 503)
    end

    private def check!(response : HTTP::Client::Response, allow : Array(Int32) = [] of Int32) : Nil
      return if response.success? || allow.includes?(response.status_code)
      message = JSON.parse(response.body)["message"]?.try(&.as_s?) rescue nil
      raise Error.new(message || "Docker responded #{response.status_code}", response.status_code)
    end
  end
end
