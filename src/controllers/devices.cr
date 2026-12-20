# The devices a bridge exposes, read over Matter, and controls for them that use
# standard Matter clusters (on/off, level, thermostat and fan control)
class App::Devices < App::Authenticated
  base "/api/bridges/:bridge_id/devices"

  getter bridges : BridgeManager { BridgeManager.instance }

  # the bridge's devices with their current state: reachable, on/off, level,
  # thermostat (temperatures, mode, set points), fan (mode, speed, swing), media
  # playback, button presses, occupancy, contact and battery. A device's labelled
  # parts are its `controls`, each with its own endpoint, placed by its `layout`.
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
  # (°C); `fan_mode` (off, low, medium, high, auto); `fan_percent` (0-100); `rock`
  # (swing: 0 off, 1 left/right, 2 up/down); `play`, `pause` and `stop`; and `key`, a
  # remote control key (up, down, left, right, select, back, home, menu, volume_up,
  # volume_down, mute, channel_up, channel_down, 0 to 9). The endpoint is the device's,
  # or that of one of its `controls`. Returns the device's state afterwards.
  @[AC::MCP(ui: "devices/status.html", behaviour: :idempotent)]
  @[AC::Route::POST("/:endpoint/command", body: :command)]
  def command(bridge_id : String, endpoint : UInt16, command : DeviceCommand) : DeviceModel::Device
    require_admin!
    bridge = bridges.find(bridge_id)
    command.apply(bridge.link, endpoint, device(bridge, endpoint).find(endpoint))
    bridge.refresh_matter
    bridge.publish
    device(bridge, endpoint)
  end

  # arranges a device's controls in a grid: how many columns, and the row and
  # column of each control's endpoint, counting from 1. Controls left out go in the
  # cells that are free. Returns the device with its new `layout`.
  @[AC::Route::PUT("/:endpoint/layout", body: :arrangement)]
  def arrange(bridge_id : String, endpoint : UInt16, arrangement : DeviceLayout::Arrangement) : DeviceModel::Device
    require_admin!
    bridge = bridges.find(bridge_id)
    DeviceLayout.store(bridge.id, device(bridge, endpoint), arrangement)
    bridge.refresh_matter
    device(bridge, endpoint)
  end

  # removes the arrangement made in the manager, so the controls go where the
  # bridge's semantic tags say, or in order when it has none
  @[AC::Route::DELETE("/:endpoint/layout")]
  def reset_layout(bridge_id : String, endpoint : UInt16) : DeviceModel::Device
    require_admin!
    bridge = bridges.find(bridge_id)
    DeviceLayout.store(bridge.id, device(bridge, endpoint), nil)
    bridge.refresh_matter
    device(bridge, endpoint)
  end

  private def device(bridge : Bridge, endpoint : UInt16) : DeviceModel::Device
    bridge.device?(endpoint) ||
      raise BridgeManager::NotFound.new("#{bridge.id} has no device on endpoint #{endpoint}")
  end
end
