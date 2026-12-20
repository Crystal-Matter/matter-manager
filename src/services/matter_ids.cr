module App
  # Matter cluster, attribute, command and device type IDs from the Matter
  # specification, for the clusters the manager reads and controls
  module Ids
    DESCRIPTOR       = 0x001D_u32
    DEVICE_TYPE_LIST =      0_u32
    PARTS_LIST       =      3_u32
    TAG_LIST         =      4_u32

    FIXED_LABEL = 0x0040_u32
    LABEL_LIST  =      0_u32

    # standard semantic tag namespaces, for the tags in a Descriptor's TagList
    NAMESPACE_NUMBER   = 0x07_i64
    NAMESPACE_POSITION = 0x08_i64
    POSITION_LEFT      =    0_i64
    POSITION_RIGHT     =    1_i64
    POSITION_TOP       =    2_i64
    POSITION_BOTTOM    =    3_i64
    POSITION_MIDDLE    =    4_i64
    # the row or column number is the tag's label
    POSITION_ROW    = 5_i64
    POSITION_COLUMN = 6_i64

    BASIC_INFORMATION = 0x0028_u32
    VENDOR_NAME       =      1_u32
    VENDOR_ID         =      2_u32
    PRODUCT_NAME      =      3_u32
    PRODUCT_ID        =      4_u32
    NODE_LABEL        =      5_u32
    SOFTWARE_VERSION  = 0x000A_u32

    BRIDGED_DEVICE_BASIC_INFORMATION = 0x0039_u32
    REACHABLE                        = 0x0011_u32
    UNIQUE_ID                        = 0x0012_u32

    ADMINISTRATOR_COMMISSIONING = 0x003C_u32
    WINDOW_STATUS               =      0_u32
    ADMIN_FABRIC_INDEX          =      1_u32
    CMD_REVOKE_COMMISSIONING    =      2_u32

    OPERATIONAL_CREDENTIALS = 0x003E_u32
    FABRICS                 =      1_u32
    CURRENT_FABRIC_INDEX    =      5_u32
    CMD_REMOVE_FABRIC       = 0x000A_u32

    ON_OFF     = 0x0006_u32
    ON_OFF_ATT =      0_u32
    CMD_OFF    =      0_u32
    CMD_ON     =      1_u32
    CMD_TOGGLE =      2_u32

    LEVEL_CONTROL                 = 0x0008_u32
    CURRENT_LEVEL                 =      0_u32
    MIN_LEVEL                     =      2_u32
    MAX_LEVEL                     =      3_u32
    CMD_MOVE_TO_LEVEL_WITH_ON_OFF =      4_u32

    THERMOSTAT                 = 0x0201_u32
    LOCAL_TEMPERATURE          = 0x0000_u32
    OUTDOOR_TEMPERATURE        = 0x0001_u32
    OCCUPIED_COOLING_SETPOINT  = 0x0011_u32
    OCCUPIED_HEATING_SETPOINT  = 0x0012_u32
    MIN_HEAT_SETPOINT_LIMIT    = 0x0015_u32
    MAX_HEAT_SETPOINT_LIMIT    = 0x0016_u32
    MIN_COOL_SETPOINT_LIMIT    = 0x0017_u32
    MAX_COOL_SETPOINT_LIMIT    = 0x0018_u32
    CONTROL_SEQUENCE           = 0x001B_u32
    SYSTEM_MODE                = 0x001C_u32
    THERMOSTAT_RUNNING_MODE    = 0x001E_u32
    FEATURE_MAP                = 0xFFFC_u32
    THERMOSTAT_ATTRIBUTES_READ = [LOCAL_TEMPERATURE, OUTDOOR_TEMPERATURE, OCCUPIED_COOLING_SETPOINT,
                                  OCCUPIED_HEATING_SETPOINT, MIN_HEAT_SETPOINT_LIMIT, MAX_HEAT_SETPOINT_LIMIT,
                                  MIN_COOL_SETPOINT_LIMIT, MAX_COOL_SETPOINT_LIMIT, SYSTEM_MODE, FEATURE_MAP]
    THERMOSTAT_FEATURE_HEATING  = 0x01_i64
    THERMOSTAT_FEATURE_COOLING  = 0x02_i64
    THERMOSTAT_FEATURE_AUTOMODE = 0x20_i64

    FAN_CONTROL       = 0x0202_u32
    FAN_MODE          =      0_u32
    FAN_MODE_SEQUENCE =      1_u32
    PERCENT_SETTING   =      2_u32
    PERCENT_CURRENT   =      3_u32
    SPEED_MAX         =      4_u32
    SPEED_SETTING     =      5_u32
    ROCK_SUPPORT      =      7_u32
    ROCK_SETTING      =      8_u32

    TEMPERATURE_MEASUREMENT = 0x0402_u32
    RELATIVE_HUMIDITY       = 0x0405_u32
    MEASURED_VALUE          =      0_u32

    POWER_SOURCE          = 0x002F_u32
    BAT_PERCENT_REMAINING = 0x000C_u32
    BAT_CHARGE_LEVEL      = 0x000E_u32

    SWITCH              = 0x003B_u32
    CURRENT_POSITION    =      1_u32
    EVENT_INITIAL_PRESS =      1_u32

    BOOLEAN_STATE = 0x0045_u32
    STATE_VALUE   =      0_u32

    OCCUPANCY_SENSING = 0x0406_u32
    OCCUPANCY         =      0_u32

    MEDIA_PLAYBACK = 0x0506_u32
    CURRENT_STATE  =      0_u32
    CMD_PLAY       =      0_u32
    CMD_PAUSE      =      1_u32
    CMD_STOP       =      2_u32

    KEYPAD_INPUT              = 0x0509_u32
    CMD_SEND_KEY              =      0_u32
    KEYPAD_FEATURE_NAVIGATION =   0x01_i64
    KEYPAD_FEATURE_LOCATION   =   0x02_i64
    KEYPAD_FEATURE_NUMBERS    =   0x04_i64

    # the keys of a remote control, by the names the API takes, with their
    # HDMI-CEC codes, which Keypad Input sends
    KEYS = {
      "select" => 0x00, "up" => 0x01, "down" => 0x02, "left" => 0x03, "right" => 0x04,
      "home" => 0x09, "menu" => 0x0A, "back" => 0x0D,
      "0" => 0x20, "1" => 0x21, "2" => 0x22, "3" => 0x23, "4" => 0x24,
      "5" => 0x25, "6" => 0x26, "7" => 0x27, "8" => 0x28, "9" => 0x29,
      "enter" => 0x2B, "channel_up" => 0x30, "channel_down" => 0x31, "previous_channel" => 0x32,
      "input" => 0x34, "info" => 0x35, "power" => 0x40, "volume_up" => 0x41, "volume_down" => 0x42,
      "mute" => 0x43, "play" => 0x44, "stop" => 0x45, "pause" => 0x46, "rewind" => 0x48,
      "fast_forward" => 0x49, "guide" => 0x53,
    }

    # vendors of well known home controllers, to name the admins of a bridge
    VENDORS = {
      0x1349 => "Apple Home",
      # the fabric Apple devices share through iCloud, added alongside Apple Home
      0x1384 => "iCloud Keychain",
      0x6006 => "Google Home",
      0x1217 => "Amazon Alexa",
    }

    DEVICE_TYPES = {
      0x000E => "Aggregator",
      0x0013 => "Bridged node",
      0x0016 => "Root node",
      0x0011 => "Power source",
      0x0100 => "On/off light",
      0x0101 => "Dimmable light",
      0x010C => "Colour temperature light",
      0x010D => "Extended colour light",
      0x010A => "On/off plug-in unit",
      0x010B => "Dimmable plug-in unit",
      0x0103 => "On/off light switch",
      0x0104 => "Dimmer switch",
      0x000F => "Generic switch",
      0x0022 => "Speaker",
      0x0023 => "Casting video player",
      0x0028 => "Video player",
      0x0141 => "Audio doorbell",
      0x0142 => "Camera",
      0x0146 => "Chime",
      0x0148 => "Doorbell",
      0x002B => "Fan",
      0x002D => "Air purifier",
      0x0072 => "Room air conditioner",
      0x0301 => "Thermostat",
      0x0302 => "Temperature sensor",
      0x0307 => "Humidity sensor",
      0x0015 => "Contact sensor",
      0x0107 => "Occupancy sensor",
      0x000A => "Door lock",
      0x0202 => "Window covering",
      0x0510 => "Electrical sensor",
      0x050C => "EVSE",
      0x050F => "Water heater",
      0x0042 => "Water valve",
      0x0043 => "Water leak detector",
      0x0076 => "Smoke and CO alarm",
    }

    # device types that describe the endpoint's role rather than what it is
    UTILITY_TYPES = {0x0013, 0x0011, 0x0510}

    def self.device_type_name(id : Int) : String
      DEVICE_TYPES[id.to_i]? || "Device type 0x#{id.to_s(16).rjust(4, '0')}"
    end
  end
end
