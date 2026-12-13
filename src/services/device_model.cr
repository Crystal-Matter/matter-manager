require "json"

module App
  # What the manager knows about a bridge over Matter, built from attribute reads
  module DeviceModel
    alias Path = Matter::InteractionModel::AttributePath

    SYSTEM_MODES = {
      0 => "off", 1 => "auto", 3 => "cool", 4 => "heat", 5 => "emergency_heat",
      6 => "precooling", 7 => "fan_only", 8 => "dry", 9 => "sleep",
    }
    FAN_MODES     = {0 => "off", 1 => "low", 2 => "medium", 3 => "high", 4 => "on", 5 => "auto", 6 => "smart"}
    FAN_SEQUENCES = {
      0 => %w[off low medium high], 1 => %w[off low high], 2 => %w[off low medium high auto],
      3 => %w[off low high auto], 4 => %w[off high auto], 5 => %w[off high],
    }

    # the reads made each time a bridge is polled, each within the nine paths every
    # Matter server must accept in one request
    def self.status_reads : Array(Array(Path))
      [
        [
          Path.new(endpoint: 0_u16, cluster: Ids::BASIC_INFORMATION),
          Path.new(endpoint: 0_u16, cluster: Ids::OPERATIONAL_CREDENTIALS, attribute: Ids::FABRICS),
          Path.new(endpoint: 0_u16, cluster: Ids::OPERATIONAL_CREDENTIALS, attribute: Ids::CURRENT_FABRIC_INDEX),
          Path.new(endpoint: 0_u16, cluster: Ids::ADMINISTRATOR_COMMISSIONING, attribute: Ids::WINDOW_STATUS),
          Path.new(cluster: Ids::DESCRIPTOR, attribute: Ids::DEVICE_TYPE_LIST),
          Path.new(cluster: Ids::DESCRIPTOR, attribute: Ids::PARTS_LIST),
          Path.new(cluster: Ids::BRIDGED_DEVICE_BASIC_INFORMATION),
        ],
        [
          Path.new(cluster: Ids::ON_OFF, attribute: Ids::ON_OFF_ATT),
          Path.new(cluster: Ids::LEVEL_CONTROL, attribute: Ids::CURRENT_LEVEL),
          Path.new(cluster: Ids::LEVEL_CONTROL, attribute: Ids::MIN_LEVEL),
          Path.new(cluster: Ids::LEVEL_CONTROL, attribute: Ids::MAX_LEVEL),
          Path.new(cluster: Ids::FAN_CONTROL),
          Path.new(cluster: Ids::TEMPERATURE_MEASUREMENT, attribute: Ids::MEASURED_VALUE),
          Path.new(cluster: Ids::RELATIVE_HUMIDITY, attribute: Ids::MEASURED_VALUE),
          Path.new(cluster: Ids::THERMOSTAT),
        ],
      ]
    end

    struct Admin
      include JSON::Serializable

      getter fabric_index : Int64
      getter vendor_id : Int64
      getter label : String
      # the home controller, when the vendor is a well known one
      getter controller : String?
      # true for the manager's own fabric
      getter? manager : Bool

      def initialize(@fabric_index, @vendor_id, @label, @controller, @manager)
      end
    end

    struct Level
      include JSON::Serializable
      getter current : Int64?
      getter min : Int64
      getter max : Int64

      def initialize(@current, @min, @max)
      end

      # the level as a percentage of its range
      def percent : Int32?
        current.try { |level| max == min ? 100 : (((level - min) * 100.0) / (max - min)).round.to_i }
      end
    end

    struct Thermostat
      include JSON::Serializable
      getter local_temperature : Float64?
      getter outdoor_temperature : Float64?
      getter system_mode : String?
      getter modes : Array(String)
      getter cooling_setpoint : Float64?
      getter heating_setpoint : Float64?
      getter min_setpoint : Float64?
      getter max_setpoint : Float64?

      def initialize(@local_temperature, @outdoor_temperature, @system_mode, @modes, @cooling_setpoint,
                     @heating_setpoint, @min_setpoint, @max_setpoint)
      end
    end

    struct Fan
      include JSON::Serializable
      getter mode : String?
      getter modes : Array(String)
      getter percent : Int64?
      getter speed_max : Int64?
      # Matter rock support bitmap: 1 left/right, 2 up/down, 4 round
      getter rock_support : Int64?
      getter rock_setting : Int64?

      def initialize(@mode, @modes, @percent, @speed_max, @rock_support, @rock_setting)
      end
    end

    class Device
      include JSON::Serializable

      getter endpoint : UInt16
      property name : String
      property unique_id : String? = nil
      property types : Array(String) = [] of String
      property type_ids : Array(Int64) = [] of Int64
      # nil when the device doesn't report reachability, i.e. it isn't bridged
      property reachable : Bool? = nil
      property on_off : Bool? = nil
      property level : Level? = nil
      property thermostat : Thermostat? = nil
      property fan : Fan? = nil
      property temperature : Float64? = nil
      property humidity : Float64? = nil
      # endpoints merged into this device, such as the parts of a composed device
      property parts : Array(UInt16) = [] of UInt16

      def initialize(@endpoint, @name)
      end

      def responding? : Bool
        reachable != false
      end
    end

    struct Snapshot
      include JSON::Serializable

      getter vendor_name : String?
      getter vendor_id : Int64?
      getter product_name : String?
      getter product_id : Int64?
      getter node_label : String?
      getter software_version : String?
      getter admins : Array(Admin)
      getter? pairing_window_open : Bool
      getter devices : Array(Device)

      def initialize(@vendor_name, @vendor_id, @product_name, @product_id, @node_label, @software_version,
                     @admins, @pairing_window_open, @devices)
      end

      def responding : Int32
        devices.count(&.responding?)
      end
    end

    # Values keyed by endpoint, cluster and attribute
    class Values
      def initialize(values : Array(MatterController::AttributeValue))
        @values = {} of {UInt16, UInt32, UInt32} => JSON::Any
        values.each { |value| @values[{value.endpoint, value.cluster, value.attribute}] = value.value }
      end

      def [](endpoint : UInt16, cluster : UInt32, attribute : UInt32) : JSON::Any?
        @values[{endpoint, cluster, attribute}]?
      end

      def int(endpoint, cluster, attribute) : Int64?
        self[endpoint, cluster, attribute].try(&.as_i64?)
      end

      def string(endpoint, cluster, attribute) : String?
        self[endpoint, cluster, attribute].try(&.as_s?).presence
      end

      # a temperature in hundredths of a degree
      def temperature(endpoint, cluster, attribute) : Float64?
        int(endpoint, cluster, attribute).try { |value| value / 100.0 }
      end

      def has_cluster?(endpoint : UInt16, cluster : UInt32) : Bool
        @values.each_key.any? { |key| key[0] == endpoint && key[1] == cluster }
      end

      def endpoints : Array(UInt16)
        @values.keys.map(&.[0]).uniq!.sort!
      end
    end

    def self.snapshot(values : Array(MatterController::AttributeValue), fabric : Matter::Controller::FabricInfo?) : Snapshot
      data = Values.new(values)
      Snapshot.new(
        vendor_name: data.string(0_u16, Ids::BASIC_INFORMATION, Ids::VENDOR_NAME),
        vendor_id: data.int(0_u16, Ids::BASIC_INFORMATION, Ids::VENDOR_ID),
        product_name: data.string(0_u16, Ids::BASIC_INFORMATION, Ids::PRODUCT_NAME),
        product_id: data.int(0_u16, Ids::BASIC_INFORMATION, Ids::PRODUCT_ID),
        node_label: data.string(0_u16, Ids::BASIC_INFORMATION, Ids::NODE_LABEL),
        software_version: data.string(0_u16, Ids::BASIC_INFORMATION, Ids::SOFTWARE_VERSION),
        admins: admins(data, fabric),
        pairing_window_open: data.int(0_u16, Ids::ADMINISTRATOR_COMMISSIONING, Ids::WINDOW_STATUS).try(&.> 0) || false,
        devices: devices(data),
      )
    end

    def self.admins(data : Values, fabric : Matter::Controller::FabricInfo?) : Array(Admin)
      entries = data[0_u16, Ids::OPERATIONAL_CREDENTIALS, Ids::FABRICS].try(&.as_a?) || return [] of Admin
      own_index = data.int(0_u16, Ids::OPERATIONAL_CREDENTIALS, Ids::CURRENT_FABRIC_INDEX)
      entries.compact_map do |entry|
        fields = entry.as_h? || next
        index = fields["254"]?.try(&.as_i64?) || next
        vendor = fields["2"]?.try(&.as_i64?) || 0_i64
        label = fields["5"]?.try(&.as_s?) || ""
        root_key = fields["1"]?.try(&.as_s?)
        manager = index == own_index || (!!fabric && root_key == fabric.try(&.root_public_key.hexstring))
        controller = manager ? NAME : Ids::VENDORS[vendor.to_i]?
        Admin.new(index, vendor, label, controller, manager)
      end
    end

    def self.devices(data : Values) : Array(Device)
      endpoints = data.endpoints.reject(&.zero?)
      type_ids = endpoints.to_h do |endpoint|
        ids = data[endpoint, Ids::DESCRIPTOR, Ids::DEVICE_TYPE_LIST].try(&.as_a?).try(&.compact_map(&.as_h?.try(&.["0"]?.try(&.as_i64?)))) || [] of Int64
        {endpoint, ids}
      end
      bridged = endpoints.select { |endpoint| data.has_cluster?(endpoint, Ids::BRIDGED_DEVICE_BASIC_INFORMATION) }

      # endpoints belonging to a bridged device, other than the device's own endpoint
      owner = {} of UInt16 => UInt16
      bridged.each do |endpoint|
        data[endpoint, Ids::DESCRIPTOR, Ids::PARTS_LIST].try(&.as_a?).try &.each do |part|
          part.as_i64?.try { |child| owner[child.to_u16] = endpoint }
        end
      end

      devices = {} of UInt16 => Device
      endpoints.each do |endpoint|
        ids = type_ids[endpoint]? || [] of Int64
        next if ids.empty? || ids.all? { |id| id == 0x000E } # aggregators
        next if owner.has_key?(endpoint)
        device = Device.new(endpoint, "Endpoint #{endpoint}")
        devices[endpoint] = device
      end
      owner.each do |child, parent|
        devices[parent]?.try &.parts.<<(child)
      end

      devices.each_value do |device|
        ([device.endpoint] + device.parts).each { |endpoint| describe(device, endpoint, data, type_ids[endpoint]? || [] of Int64) }
        device.parts.sort!
      end
      devices.values.sort_by!(&.endpoint)
    end

    private def self.describe(device : Device, endpoint : UInt16, data : Values, ids : Array(Int64)) : Nil
      ids.each do |id|
        next if id == 0x000E || device.type_ids.includes?(id)
        device.type_ids << id
        device.types << Ids.device_type_name(id) unless Ids::UTILITY_TYPES.includes?(id)
      end

      bdbi = Ids::BRIDGED_DEVICE_BASIC_INFORMATION
      if name = data.string(endpoint, bdbi, Ids::NODE_LABEL) || data.string(endpoint, bdbi, Ids::PRODUCT_NAME)
        device.name = name if endpoint == device.endpoint
      end
      data.string(endpoint, bdbi, Ids::UNIQUE_ID).try { |id| device.unique_id ||= id }
      data[endpoint, bdbi, Ids::REACHABLE].try(&.as_bool?).try { |reachable| device.reachable = reachable }

      data[endpoint, Ids::ON_OFF, Ids::ON_OFF_ATT].try(&.as_bool?).try { |value| device.on_off = value }

      if data.has_cluster?(endpoint, Ids::LEVEL_CONTROL)
        device.level = Level.new(
          data.int(endpoint, Ids::LEVEL_CONTROL, Ids::CURRENT_LEVEL),
          data.int(endpoint, Ids::LEVEL_CONTROL, Ids::MIN_LEVEL) || 1_i64,
          data.int(endpoint, Ids::LEVEL_CONTROL, Ids::MAX_LEVEL) || 254_i64)
      end

      # commands go to the device's own endpoint, so a part's thermostat (such as
      # the native water heater under an EcoNet heater) doesn't replace its state
      if data.has_cluster?(endpoint, Ids::THERMOSTAT) && device.thermostat.nil?
        device.thermostat = thermostat(endpoint, data, data.has_cluster?(endpoint, Ids::FAN_CONTROL))
      end

      if data.has_cluster?(endpoint, Ids::FAN_CONTROL)
        sequence = data.int(endpoint, Ids::FAN_CONTROL, Ids::FAN_MODE_SEQUENCE) || 2_i64
        device.fan = Fan.new(
          mode: data.int(endpoint, Ids::FAN_CONTROL, Ids::FAN_MODE).try { |mode| FAN_MODES[mode.to_i]? },
          modes: FAN_SEQUENCES[sequence.to_i]? || FAN_SEQUENCES[2],
          percent: data.int(endpoint, Ids::FAN_CONTROL, Ids::PERCENT_SETTING) || data.int(endpoint, Ids::FAN_CONTROL, Ids::PERCENT_CURRENT),
          speed_max: data.int(endpoint, Ids::FAN_CONTROL, Ids::SPEED_MAX),
          rock_support: data.int(endpoint, Ids::FAN_CONTROL, Ids::ROCK_SUPPORT),
          rock_setting: data.int(endpoint, Ids::FAN_CONTROL, Ids::ROCK_SETTING))
      end

      data.temperature(endpoint, Ids::TEMPERATURE_MEASUREMENT, Ids::MEASURED_VALUE).try { |value| device.temperature = value }
      data.temperature(endpoint, Ids::RELATIVE_HUMIDITY, Ids::MEASURED_VALUE).try { |value| device.humidity = value }
    end

    private def self.thermostat(endpoint : UInt16, data : Values, has_fan : Bool) : Thermostat
      cluster = Ids::THERMOSTAT
      features = data.int(endpoint, cluster, Ids::FEATURE_MAP) || 0_i64
      heating = features & Ids::THERMOSTAT_FEATURE_HEATING != 0
      cooling = features & Ids::THERMOSTAT_FEATURE_COOLING != 0
      modes = ["off"]
      modes << "heat" if heating
      modes << "cool" if cooling
      modes << "auto" if features & Ids::THERMOSTAT_FEATURE_AUTOMODE != 0
      # room air conditioners also dry and just run their fan
      modes.concat(["dry", "fan_only"]) if has_fan && cooling
      mode = data.int(endpoint, cluster, Ids::SYSTEM_MODE).try { |value| SYSTEM_MODES[value.to_i]? }
      modes << mode if mode && !modes.includes?(mode)

      mins = [
        (data.temperature(endpoint, cluster, Ids::MIN_COOL_SETPOINT_LIMIT) if cooling),
        (data.temperature(endpoint, cluster, Ids::MIN_HEAT_SETPOINT_LIMIT) if heating),
      ].compact
      maxes = [
        (data.temperature(endpoint, cluster, Ids::MAX_COOL_SETPOINT_LIMIT) if cooling),
        (data.temperature(endpoint, cluster, Ids::MAX_HEAT_SETPOINT_LIMIT) if heating),
      ].compact

      Thermostat.new(
        local_temperature: data.temperature(endpoint, cluster, Ids::LOCAL_TEMPERATURE),
        outdoor_temperature: data.temperature(endpoint, cluster, Ids::OUTDOOR_TEMPERATURE),
        system_mode: mode,
        modes: modes,
        cooling_setpoint: (data.temperature(endpoint, cluster, Ids::OCCUPIED_COOLING_SETPOINT) if cooling),
        heating_setpoint: (data.temperature(endpoint, cluster, Ids::OCCUPIED_HEATING_SETPOINT) if heating),
        min_setpoint: mins.min?,
        max_setpoint: maxes.max?,
      )
    end
  end
end
