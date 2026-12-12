# The devices a bridge exposes, read over Matter, and controls for them that use
# standard Matter clusters (on/off, level, thermostat and fan control)
class App::Devices < App::Authenticated
  base "/api/bridges/:bridge_id/devices"

  getter bridges : BridgeManager { BridgeManager.instance }

  # the bridge's devices with their current state: reachable, on/off, level,
  # thermostat (temperatures, mode, set points) and fan (mode, speed, swing)
  @[AC::MCP(ui: "devices/status.html")]
  @[AC::Route::GET("/")]
  def index(
    @[AC::Param::Info(description: "the bridge's ID", example: "daikin_ac-matter")]
    bridge_id : String,
  ) : Array(DeviceModel::Device)
    bridges.find(bridge_id).devices
  end

  # one device, by its Matter endpoint number
  @[AC::MCP(ui: "devices/status.html")]
  @[AC::Route::GET("/:endpoint")]
  def show(bridge_id : String, endpoint : UInt16) : DeviceModel::Device
    device(bridges.find(bridge_id), endpoint)
  end

  # controls a device: `on`, `off` and `toggle`; `level` (percent); `system_mode`
  # (off, heat, cool, auto, dry, fan_only); `cooling_setpoint` and `heating_setpoint`
  # (°C); `fan_mode` (off, low, medium, high, auto); `fan_percent` (0-100) and `rock`
  # (swing: 0 off, 1 left/right, 2 up/down). Returns the device's state afterwards.
  @[AC::MCP(ui: "devices/status.html", behaviour: :idempotent)]
  @[AC::Route::POST("/:endpoint/command", body: :command)]
  def command(bridge_id : String, endpoint : UInt16, command : DeviceCommand) : DeviceModel::Device
    require_admin!
    bridge = bridges.find(bridge_id)
    command.apply(bridge.link, endpoint, bridge.devices.find(&.endpoint.==(endpoint)))
    bridge.refresh_matter
    bridge.publish
    device(bridge, endpoint)
  end

  private def device(bridge : Bridge, endpoint : UInt16) : DeviceModel::Device
    bridge.devices.find { |entry| entry.endpoint == endpoint || entry.parts.includes?(endpoint) } ||
      raise BridgeManager::NotFound.new("#{bridge.id} has no device on endpoint #{endpoint}")
  end
end
