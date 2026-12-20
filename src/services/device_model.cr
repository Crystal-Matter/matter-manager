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
          Path.new(cluster: Ids::DESCRIPTOR, attribute: Ids::TAG_LIST),
          Path.new(cluster: Ids::FIXED_LABEL, attribute: Ids::LABEL_LIST),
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
        [
          Path.new(cluster: Ids::MEDIA_PLAYBACK, attribute: Ids::CURRENT_STATE),
          Path.new(cluster: Ids::KEYPAD_INPUT, attribute: Ids::FEATURE_MAP),
          Path.new(cluster: Ids::SWITCH, attribute: Ids::CURRENT_POSITION),
          Path.new(cluster: Ids::OCCUPANCY_SENSING, attribute: Ids::OCCUPANCY),
          Path.new(cluster: Ids::BOOLEAN_STATE, attribute: Ids::STATE_VALUE),
          Path.new(cluster: Ids::POWER_SOURCE, attribute: Ids::BAT_PERCENT_REMAINING),
          Path.new(cluster: Ids::POWER_SOURCE, attribute: Ids::BAT_CHARGE_LEVEL),
        ],
      ]
    end

    # the presses of every button, which a bridge reports as events
    def self.press_events : Array(Matter::InteractionModel::EventPath)
      [Matter::InteractionModel::EventPath.new(cluster: Ids::SWITCH, event: Ids::EVENT_INITIAL_PRESS)]
    end

    PLAYBACK_STATES = {0 => "playing", 1 => "paused", 2 => "stopped", 3 => "buffering"}
    BATTERY_LEVELS  = {0 => "ok", 1 => "warning", 2 => "critical"}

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

    # A semantic tag from an endpoint's Descriptor, which says where or what
    # the endpoint is among others of the same kind
    struct Tag
      include JSON::Serializable
      # nil for a standard namespace
      getter manufacturer : Int64?
      getter namespace : Int64
      getter tag : Int64
      getter label : String?

      def initialize(@manufacturer, @namespace, @tag, @label)
      end

      def standard?(namespace : Int64) : Bool
        manufacturer.nil? && self.namespace == namespace
      end
    end

    struct Battery
      include JSON::Serializable
      getter percent : Float64?
      # ok, warning or critical
      getter level : String

      def initialize(@percent, @level)
      end
    end

    # What a video player or speaker is doing: playing, paused, stopped or buffering
    struct Media
      include JSON::Serializable
      getter state : String?

      def initialize(@state)
      end
    end

    # The groups of remote control keys a device takes, besides the ones every keypad has
    struct Keypad
      include JSON::Serializable
      getter? navigation : Bool
      getter? location : Bool
      getter? numbers : Bool

      def initialize(@navigation, @location, @numbers)
      end
    end

    # A push button, like a doorbell's
    struct Button
      include JSON::Serializable
      getter? pressed : Bool
      # when it was last pressed, in seconds since the epoch. nil when the
      # bridge holds no press.
      getter last_pressed : Int64?

      def initialize(@pressed, @last_pressed = nil)
      end
    end

    # Where a control sits in its device's grid of controls, counting from 1
    struct Cell
      include JSON::Serializable
      getter endpoint : UInt16
      getter row : Int32
      getter column : Int32

      def initialize(@endpoint, @row, @column)
      end
    end

    # How a device's controls are laid out
    struct Layout
      include JSON::Serializable
      # `tags` when the bridge says where its controls are, `custom` when
      # somebody arranged them in the manager, otherwise `auto`
      getter source : String
      getter columns : Int32
      getter rows : Int32
      getter cells : Array(Cell)

      def initialize(@source, @columns, @rows, @cells)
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
      # true when occupied, as for a motion sensor
      property occupancy : Bool? = nil
      # a contact sensor's state, true when closed
      property contact : Bool? = nil
      property battery : Battery? = nil
      property media : Media? = nil
      property keypad : Keypad? = nil
      property button : Button? = nil
      property tags : Array(Tag) = [] of Tag
      # the endpoints under this device, such as the parts of a composed device
      property parts : Array(UInt16) = [] of UInt16
      # the parts that are labelled controls of the device, each a device of
      # its own to send commands to. The other parts are merged into this one.
      property controls : Array(Device) = [] of Device
      # where the controls go, nil without controls
      property layout : Layout? = nil

      def initialize(@endpoint, @name)
      end

      def responding? : Bool
        reachable != false
      end

      # this device or the control of it on *endpoint*
      def find(endpoint : UInt16) : Device?
        return self if endpoint == self.endpoint
        controls.find(&.endpoint.==(endpoint))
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
        device.parts.sort!
        describe(device, device.endpoint, data, type_ids[device.endpoint]? || [] of Int64)
        device.parts.each do |part|
          ids = type_ids[part]? || [] of Int64
          if name = control_name(part, data)
            control = Device.new(part, name)
            describe(control, part, data, ids)
            device.controls << control
          else
            describe(device, part, data, ids)
          end
        end
        device.layout = DeviceLayout.arrange(device.controls) unless device.controls.empty?
      end
      devices.values.sort_by!(&.endpoint)
    end

    # The name a part of a device is labelled with, which makes it a control of
    # the device: its fixed label called "name", or the label of a tag
    def self.control_name(endpoint : UInt16, data : Values) : String?
      labels = data[endpoint, Ids::FIXED_LABEL, Ids::LABEL_LIST].try(&.as_a?) || [] of JSON::Any
      labels.each do |entry|
        fields = entry.as_h? || next
        next unless fields["0"]?.try(&.as_s?) == "name"
        fields["1"]?.try(&.as_s?).presence.try { |name| return name }
      end
      # a row or column tag's label is its number, not a name
      tags(endpoint, data).find { |tag| tag.label && !tag.standard?(Ids::NAMESPACE_POSITION) }.try(&.label)
    end

    def self.tags(endpoint : UInt16, data : Values) : Array(Tag)
      entries = data[endpoint, Ids::DESCRIPTOR, Ids::TAG_LIST].try(&.as_a?) || return [] of Tag
      entries.compact_map do |entry|
        fields = entry.as_h? || next
        namespace = fields["1"]?.try(&.as_i64?) || next
        tag = fields["2"]?.try(&.as_i64?) || next
        Tag.new(fields["0"]?.try(&.as_i64?), namespace, tag, fields["3"]?.try(&.as_s?).presence)
      end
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
      describe_sensors(device, endpoint, data)
      describe_media(device, endpoint, data)
      device.tags.concat(tags(endpoint, data)) if endpoint == device.endpoint
    end

    private def self.describe_sensors(device : Device, endpoint : UInt16, data : Values) : Nil
      data.int(endpoint, Ids::OCCUPANCY_SENSING, Ids::OCCUPANCY).try { |value| device.occupancy = value & 1 == 1 }
      data[endpoint, Ids::BOOLEAN_STATE, Ids::STATE_VALUE].try(&.as_bool?).try { |value| device.contact = value }

      if data.has_cluster?(endpoint, Ids::POWER_SOURCE)
        level = data.int(endpoint, Ids::POWER_SOURCE, Ids::BAT_CHARGE_LEVEL)
        device.battery = Battery.new(
          # counted in half percent
          data.int(endpoint, Ids::POWER_SOURCE, Ids::BAT_PERCENT_REMAINING).try { |value| value / 2.0 },
          BATTERY_LEVELS[level.try(&.to_i) || 0]? || "ok")
      end
      if position = data.int(endpoint, Ids::SWITCH, Ids::CURRENT_POSITION)
        device.button = Button.new(position > 0)
      end
    end

    private def self.describe_media(device : Device, endpoint : UInt16, data : Values) : Nil
      if data.has_cluster?(endpoint, Ids::MEDIA_PLAYBACK)
        device.media = Media.new(data.int(endpoint, Ids::MEDIA_PLAYBACK, Ids::CURRENT_STATE).try { |state| PLAYBACK_STATES[state.to_i]? })
      end
      if features = data.int(endpoint, Ids::KEYPAD_INPUT, Ids::FEATURE_MAP)
        device.keypad = Keypad.new(
          features & Ids::KEYPAD_FEATURE_NAVIGATION != 0,
          features & Ids::KEYPAD_FEATURE_LOCATION != 0,
          features & Ids::KEYPAD_FEATURE_NUMBERS != 0)
      end
    end

    # Records when each button was last pressed, from the press events read
    # from the bridge. *presses* is keyed by the button's endpoint.
    def self.record_presses(devices : Array(Device), presses : Hash(UInt16, Time)) : Nil
      devices.each do |device|
        record_presses(device.controls, presses)
        button = device.button || next
        time = ([device.endpoint] + device.parts).compact_map { |endpoint| presses[endpoint]? }.max?
        device.button = Button.new(button.pressed?, time.try(&.to_unix))
      end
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
