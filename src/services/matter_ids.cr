module App
  # Matter cluster, attribute, command and device type IDs from the Matter
  # specification, for the clusters the manager reads and controls
  module Ids
    DESCRIPTOR       = 0x001D_u32
    DEVICE_TYPE_LIST =      0_u32
    PARTS_LIST       =      3_u32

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

    # vendors of well known home controllers, to name the admins of a bridge
    VENDORS = {
      0x1349 => "Apple Home",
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
