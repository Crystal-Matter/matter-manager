require "json"

module App
  # Controls devices through standard Matter clusters, so any bridge's devices can
  # be controlled without the manager knowing anything about the bridge
  struct DeviceCommand
    include JSON::Serializable

    ACTIONS = %w[on off toggle level system_mode cooling_setpoint heating_setpoint fan_mode fan_percent rock play pause stop key]

    # one of `on`, `off`, `toggle`, `level` (percent), `system_mode` (off, auto, cool,
    # heat, dry, fan_only), `cooling_setpoint` and `heating_setpoint` (degrees
    # Celsius), `fan_mode` (off, low, medium, high, on, auto), `fan_percent` (0-100)
    # and `rock` (0 none, 1 left/right, 2 up/down, 4 round). For video players and
    # speakers: `play`, `pause`, `stop` and `key`, a remote control key (up, down,
    # left, right, select, back, home, menu, volume_up, volume_down, mute, 0 to 9...)
    getter action : String
    getter value : JSON::Any? = nil

    def initialize(@action, @value = nil)
    end

    class Invalid < Exception
    end

    # Runs the command against an endpoint of a node
    def apply(link : MatterController::NodeLink, endpoint : UInt16, device : DeviceModel::Device?) : Nil
      case action
      when "on"     then link.invoke(endpoint, Ids::ON_OFF, Ids::CMD_ON)
      when "off"    then link.invoke(endpoint, Ids::ON_OFF, Ids::CMD_OFF)
      when "toggle" then link.invoke(endpoint, Ids::ON_OFF, Ids::CMD_TOGGLE)
      when "level"
        percent = number.clamp(0.0, 100.0)
        level = device.try(&.level)
        min, max = level ? {level.min, level.max} : {1_i64, 254_i64}
        target = (min + (max - min) * percent / 100.0).round.to_u8
        fields = TLV::Any.new({
          0_u8 => TLV::Any.new(target, 0_u8),
          1_u8 => TLV::Any.new(nil, 1_u8),
          2_u8 => TLV::Any.new(0_u8, 2_u8),
          3_u8 => TLV::Any.new(0_u8, 3_u8),
        } of TLV::TagId => TLV::Any)
        link.invoke(endpoint, Ids::LEVEL_CONTROL, Ids::CMD_MOVE_TO_LEVEL_WITH_ON_OFF, fields.to_slice)
      when "system_mode"
        mode = DeviceModel::SYSTEM_MODES.key_for?(text) || raise Invalid.new("unknown system mode #{text}")
        link.write(endpoint, Ids::THERMOSTAT, Ids::SYSTEM_MODE, TLV::Any.new(mode.to_u8))
      when "cooling_setpoint"
        link.write(endpoint, Ids::THERMOSTAT, Ids::OCCUPIED_COOLING_SETPOINT, TLV::Any.new(centi_degrees))
      when "heating_setpoint"
        link.write(endpoint, Ids::THERMOSTAT, Ids::OCCUPIED_HEATING_SETPOINT, TLV::Any.new(centi_degrees))
      when "fan_mode"
        mode = DeviceModel::FAN_MODES.key_for?(text) || raise Invalid.new("unknown fan mode #{text}")
        link.write(endpoint, Ids::FAN_CONTROL, Ids::FAN_MODE, TLV::Any.new(mode.to_u8))
      when "fan_percent"
        link.write(endpoint, Ids::FAN_CONTROL, Ids::PERCENT_SETTING, TLV::Any.new(number.clamp(0.0, 100.0).round.to_u8))
      when "rock"
        link.write(endpoint, Ids::FAN_CONTROL, Ids::ROCK_SETTING, TLV::Any.new(number.to_u8))
      when "play", "pause", "stop", "key"
        media(link, endpoint, device.try(&.name) || "the device")
      else
        raise Invalid.new("unknown action #{action}, expected one of #{ACTIONS.join(", ")}")
      end
    end

    private def media(link : MatterController::NodeLink, endpoint : UInt16, name : String) : Nil
      case action
      when "play"  then link.invoke(endpoint, Ids::MEDIA_PLAYBACK, Ids::CMD_PLAY)
      when "pause" then link.invoke(endpoint, Ids::MEDIA_PLAYBACK, Ids::CMD_PAUSE)
      when "stop"  then link.invoke(endpoint, Ids::MEDIA_PLAYBACK, Ids::CMD_STOP)
      else
        code = Ids::KEYS[text]? || raise Invalid.new("unknown key #{text}, expected one of #{Ids::KEYS.keys.join(", ")}")
        fields = TLV::Any.new({0_u8 => TLV::Any.new(code.to_u8, 0_u8)} of TLV::TagId => TLV::Any)
        # the response says whether the device took the key
        status = link.invoke(endpoint, Ids::KEYPAD_INPUT, Ids::CMD_SEND_KEY, fields.to_slice).try(&.["0"]?).try(&.as_i64?)
        raise Invalid.new("#{name} doesn't take the #{text} key") if status == 1
        raise Invalid.new("#{name} can't take keys right now") if status == 2
      end
    end

    private def number : Float64
      value.try { |given| given.as_f? || given.as_i64?.try(&.to_f) || given.as_s?.try(&.to_f?) } ||
        raise Invalid.new("#{action} needs a number value")
    end

    private def text : String
      value.try(&.as_s?) || raise Invalid.new("#{action} needs a text value")
    end

    private def centi_degrees : Int16
      degrees = number
      raise Invalid.new("#{degrees}°C is out of range") unless -50.0 <= degrees <= 100.0
      (degrees * 100).round.to_i16
    end
  end
end
