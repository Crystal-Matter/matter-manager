require "matter"
require "matter/controller"
require "json"

module App
  # The manager's Matter controller. It has its own fabric (created when the first
  # bridge is commissioned) and is one more admin of each bridge, alongside home
  # controllers such as Apple Home, using Matter's multi-admin support.
  class MatterController
    Log = App::Log.for("matter")

    OPERATION_TIMEOUT     = 15.seconds
    COMMISSIONING_TIMEOUT = 60.seconds

    getter store : Matter::Controller::StateStore

    def initialize(path : String = File.join(STATE_PATH, "matter.yml"))
      Dir.mkdir_p(File.dirname(path))
      @store = Matter::Controller::StateStore.new(Matter::Storage::YamlFile.new(path))
      @lock = Mutex.new
      @counter = Matter::Transport::MessageCounter.new
      @counter_lock = Mutex.new
    end

    # A client for talking to bridges. Every client uses the manager's one controller
    # Node ID, and the library allows only one message counter per Node ID, so they
    # all share a single durable counter, each with its own socket and sessions.
    # Before the first bridge is commissioned there's no Node ID yet, and the client
    # gets a temporary one.
    def new_client : Matter::Controller::Client
      state = @store.load
      source = state.commissioner_node_id
      return Matter::Controller::Client.new if source == Matter::DataType::NodeId::UNSPECIFIED
      @counter_lock.synchronize { @store.bind_transport_counter(@counter) }
      Matter::Controller::Client.new(counter_lease: @store.counter_lease(source), shared_message_counter: @counter)
    end

    # The fabric the manager administers bridges on, nil until a bridge is commissioned
    def fabric : Matter::Controller::FabricInfo?
      @store.load.fabric
    end

    # Commissions a bridge onto the manager's fabric using a pairing code, which the
    # bridge prints while it isn't commissioned, or a home controller shows when it
    # opens a pairing window
    def commission(node_id : UInt64, manual_code : String, peer : Socket::IPAddress) : Nil
      @lock.synchronize do
        client = new_client
        # bridges built with the Crystal matter library use the test attestation certificates
        verifier = Matter::Controller::DeviceAttestationVerifier.new(
          Matter::Controller::AttestationTrustStore.matter_test_fixture)
        commissioner = Matter::Controller::Commissioning::Commissioner.new(@store, client,
          timeout: COMMISSIONING_TIMEOUT, attestation_verifier: verifier)
        begin
          commissioner.pairing_code(node_id, manual_code, peer: peer)
        ensure
          commissioner.close
        end
      end
      Log.info { "commissioned node 0x#{node_id.to_s(16)} at #{peer}" }
    end

    def link(node_id : UInt64, peer : Socket::IPAddress) : NodeLink
      NodeLink.new(self, node_id, peer)
    end

    # A value read from a node
    record AttributeValue, endpoint : UInt16, cluster : UInt32, attribute : UInt32, value : JSON::Any do
      include JSON::Serializable
    end

    # An event read from a node. *time* is when the node says it happened.
    record EventRecord, endpoint : UInt16, cluster : UInt32, event : UInt32, number : UInt64, time : Time?

    # A connection to one commissioned node. Operations are serialised, and the CASE
    # session is set up on first use and again after any failure.
    class NodeLink
      Log = MatterController::Log

      getter node_id : UInt64
      property peer : Socket::IPAddress
      @client : Matter::Controller::Client? = nil
      @session : Matter::Session::SecureContext? = nil

      def initialize(@controller : MatterController, @node_id : UInt64, @peer : Socket::IPAddress)
        @mutex = Mutex.new
      end

      def connected? : Bool
        !@session.nil?
      end

      def read(paths : Array(Matter::InteractionModel::AttributePath), fabric_filtered : Bool = true) : Array(AttributeValue)
        with_session do |interaction, session, peer|
          report = interaction.read(session, peer, attribute_paths: paths, fabric_filtered: fabric_filtered)
          MatterController.values(report)
        end
      end

      # The events on *paths* the node still holds, from event number *minimum*
      def read_events(paths : Array(Matter::InteractionModel::EventPath), minimum : UInt64? = nil) : Array(EventRecord)
        with_session do |interaction, session, peer|
          report = interaction.read_events(session, peer, paths, event_min: minimum)
          MatterController.events(report)
        end
      end

      def write(endpoint : UInt16, cluster : UInt32, attribute : UInt32, value : TLV::Any, timed : Bool = false) : Nil
        with_session do |interaction, session, peer|
          response = interaction.write_attribute(session, peer, endpoint, cluster, attribute, value.to_slice, timed_request: timed)
          response.write_responses.try &.each do |entry|
            status = entry.status.status
            unless status == Matter::InteractionModel::StatusCode::Success.value
              raise Matter::ClusterError.from_wire("write failed (status 0x#{status.to_s(16)})", status, entry.status.cluster_status)
            end
          end
        end
      end

      def invoke(endpoint : UInt16, cluster : UInt32, command : UInt32, fields : Bytes = Bytes.empty, timed : Bool = false) : JSON::Any?
        with_session do |interaction, session, peer|
          response = interaction.invoke(session: session, peer: peer, endpoint_id: endpoint, cluster_id: cluster,
            command_id: command, fields: fields, timed_request: timed)
          entry = response.invoke_responses.first?
          if status = entry.try(&.command_status).try(&.status)
            unless status.status == Matter::InteractionModel::StatusCode::Success.value
              raise Matter::ClusterError.from_wire("command failed (status 0x#{status.status.to_s(16)})", status.status, status.cluster_status)
            end
          end
          entry.try(&.command_data).try(&.command_fields).try { |data| MatterController.to_json(data) }
        end
      end

      # Opens a pairing window so another controller, such as Apple Home, can add the
      # bridge. Returns the window's passcode and discriminator.
      def open_pairing_window(seconds : UInt16) : Matter::Controller::Commissioning::CommissioningWindowOpener::EnhancedWindow
        with_session do |interaction, session, peer|
          Matter::Controller::Commissioning::CommissioningWindowOpener.new.open_enhanced(
            im: interaction, session: session, peer: peer, timeout_seconds: seconds,
            iterations: 1000_u32, discriminator: Matter::SetupPayload.generate_random_discriminator)
        end
      end

      def close_pairing_window : Nil
        invoke(Matter::Node::ROOT_ENDPOINT_ID, Ids::ADMINISTRATOR_COMMISSIONING, Ids::CMD_REVOKE_COMMISSIONING, timed: true)
      end

      # Removes the manager's fabric from the node, used when a bridge is uninstalled
      def leave_fabric : Nil
        values = read([Matter::InteractionModel::AttributePath.new(endpoint: 0_u16,
          cluster: Ids::OPERATIONAL_CREDENTIALS, attribute: Ids::CURRENT_FABRIC_INDEX)])
        index = values.first?.try(&.value.as_i?) || return
        fields = TLV::Any.new({0_u8 => TLV::Any.new(index.to_u8, 0_u8)} of TLV::TagId => TLV::Any).to_slice
        invoke(0_u16, Ids::OPERATIONAL_CREDENTIALS, Ids::CMD_REMOVE_FABRIC, fields)
      rescue error : Matter::Error | IO::Error
        Log.warn { "node 0x#{@node_id.to_s(16)} didn't leave the fabric: #{error.message}" }
      ensure
        disconnect
      end

      def disconnect : Nil
        @mutex.synchronize { reset }
      end

      private def with_session(&)
        @mutex.synchronize do
          attempts = 0
          loop do
            attempts += 1
            client, session = connect
            im = Matter::Controller::ImClient.new(client, OPERATION_TIMEOUT)
            begin
              return yield im, session, @peer
            rescue error : Matter::ProtocolError | Matter::SessionError | Matter::TransportError | IO::Error
              reset
              raise error if attempts >= 2
              Log.debug { "node 0x#{@node_id.to_s(16)}: #{error.message}, setting up a new session" }
            end
          end
        end
      end

      private def connect : {Matter::Controller::Client, Matter::Session::SecureContext}
        if (client = @client) && (session = @session)
          return {client, session}
        end
        store = @controller.store
        fabric = store.load.fabric || raise Matter::CommissioningError.new("the manager hasn't commissioned any bridges")
        client = @controller.new_client
        begin
          pairing = Matter::Controller::Pairing::CasePairing.new(
            resumption_store: Matter::Session::Case::ResumptionStore.new(store.backend))
          session = pairing.pair(client, @peer, fabric, peer_node_id: @node_id, timeout: OPERATION_TIMEOUT)
        rescue error
          client.close
          raise error
        end
        @client = client
        @session = session
        {client, session}
      end

      private def reset : Nil
        @client.try &.close
        @client = nil
        @session = nil
      end
    end

    # The attribute values in a read report
    def self.values(report : Matter::InteractionModel::ReportDataMessage) : Array(AttributeValue)
      values = [] of AttributeValue
      report.attribute_reports.try &.each do |entry|
        data = entry.attribute_data || next
        path = data.path
        endpoint = path.endpoint || next
        cluster = path.cluster || next
        attribute = path.attribute || next
        values << AttributeValue.new(endpoint, cluster, attribute, to_json(data.data))
      end
      values
    end

    # The events in a read report
    def self.events(report : Matter::InteractionModel::ReportDataMessage) : Array(EventRecord)
      events = [] of EventRecord
      report.event_reports.try &.each do |entry|
        data = entry.event_data || next
        path = data.path
        endpoint = path.endpoint || next
        cluster = path.cluster || next
        event = path.event || next
        time = data.epoch_timestamp.try { |stamp| Time.unix_ms(stamp.to_i64) }
        events << EventRecord.new(endpoint, cluster, event, data.event_number, time)
      end
      events
    end

    # TLV as JSON: structures become objects keyed by context tag, byte strings hex
    def self.to_json(value : TLV::Any) : JSON::Any
      case raw = value.value
      when Nil     then JSON::Any.new(nil)
      when Bool    then JSON::Any.new(raw)
      when String  then JSON::Any.new(raw)
      when Bytes   then JSON::Any.new(raw.hexstring)
      when Float32 then JSON::Any.new(raw.to_f64)
      when Float64 then JSON::Any.new(raw)
      when UInt64
        raw > Int64::MAX ? JSON::Any.new(raw.to_s) : JSON::Any.new(raw.to_i64)
      when Int
        JSON::Any.new(raw.to_i64)
      when Array(TLV::Any)
        JSON::Any.new(raw.map { |item| to_json(item) })
      when Hash
        JSON::Any.new(raw.to_h { |tag, item| {tag_name(tag), to_json(item)} })
      when Array
        JSON::Any.new(raw.map { |item| scalar_json(item) })
      else
        JSON::Any.new(raw.to_s)
      end
    end

    private def self.scalar_json(item) : JSON::Any
      case item
      when Bytes   then JSON::Any.new(item.hexstring)
      when String  then JSON::Any.new(item)
      when Bool    then JSON::Any.new(item)
      when Float32 then JSON::Any.new(item.to_f64)
      when Float64 then JSON::Any.new(item)
      when UInt64  then item > Int64::MAX ? JSON::Any.new(item.to_s) : JSON::Any.new(item.to_i64)
      when Int     then JSON::Any.new(item.to_i64)
      else              JSON::Any.new(item.to_s)
      end
    end

    private def self.tag_name(tag : TLV::TagId) : String
      case tag
      when UInt8 then tag.to_s
      else            tag.to_a.join(':')
      end
    end
  end
end
