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
      end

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
