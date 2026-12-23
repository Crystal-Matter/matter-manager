require "./spec_helper"

private def value(endpoint : Int32, cluster : UInt32, attribute : UInt32, json) : App::MatterController::AttributeValue
  App::MatterController::AttributeValue.new(endpoint.to_u16, cluster, attribute, JSON.parse(json.to_json))
end

private def types(*ids : Int32) : Array(Hash(String, Int32))
  ids.map { |id| {"0" => id, "1" => 1} }.to_a
end

# the grouped controls of a TV, as the Samsung bridge exposes them
private def tv_controls : Array(App::MatterController::AttributeValue)
  values = [
    value(3, App::Ids::DESCRIPTOR, App::Ids::DEVICE_TYPE_LIST, types(0x0013)),
    value(3, App::Ids::DESCRIPTOR, App::Ids::PARTS_LIST, [4, 5, 6]),
    value(3, App::Ids::BRIDGED_DEVICE_BASIC_INFORMATION, App::Ids::NODE_LABEL, "Frame TV Controls"),
    value(3, App::Ids::BRIDGED_DEVICE_BASIC_INFORMATION, App::Ids::UNIQUE_ID, "controls-1"),
    value(3, App::Ids::BRIDGED_DEVICE_BASIC_INFORMATION, App::Ids::REACHABLE, true),
  ]
  {"Power" => true, "Mute" => false, "Volume Up" => false}.each_with_index do |(name, enabled), index|
    endpoint = 4 + index
    values << value(endpoint, App::Ids::DESCRIPTOR, App::Ids::DEVICE_TYPE_LIST, types(0x0103))
    values << value(endpoint, App::Ids::DESCRIPTOR, App::Ids::TAG_LIST, [
      {"0" => nil, "1" => 7, "2" => index + 1},
      {"0" => 0xFFF1, "1" => 1, "2" => index + 1, "3" => name},
    ])
    values << value(endpoint, App::Ids::FIXED_LABEL, App::Ids::LABEL_LIST, [{"0" => "name", "1" => name}])
    values << value(endpoint, App::Ids::ON_OFF, App::Ids::ON_OFF_ATT, enabled)
  end
  values
end

# a Common Position tag
private def position(tag : Int32, label : String? = nil) : App::DeviceModel::Tag
  App::DeviceModel::Tag.new(nil, 8_i64, tag.to_i64, label)
end

private def control(endpoint : Int32, name : String, *tags : App::DeviceModel::Tag) : App::DeviceModel::Device
  device = App::DeviceModel::Device.new(endpoint.to_u16, name)
  device.tags = tags.to_a
  device
end

private def cells(layout : App::DeviceModel::Layout) : Hash(Int32, {Int32, Int32})
  layout.cells.to_h { |cell| {cell.endpoint.to_i, {cell.row, cell.column}} }
end

module App
  describe DeviceModel do
    it "groups a bridged device's parts, keeping the device's own thermostat" do
      data = DeviceModel::Values.new([
        value(1, Ids::DESCRIPTOR, Ids::DEVICE_TYPE_LIST, types(0x000E)),
        value(1, Ids::DESCRIPTOR, Ids::PARTS_LIST, [2, 3, 4]),
        # an EcoNet heater: a thermostat with the native water heater and an electrical sensor as parts
        value(2, Ids::DESCRIPTOR, Ids::DEVICE_TYPE_LIST, types(0x0301, 0x0013)),
        value(2, Ids::DESCRIPTOR, Ids::PARTS_LIST, [3, 4]),
        value(2, Ids::BRIDGED_DEVICE_BASIC_INFORMATION, Ids::NODE_LABEL, "Hot water"),
        value(2, Ids::BRIDGED_DEVICE_BASIC_INFORMATION, Ids::REACHABLE, true),
        value(2, Ids::THERMOSTAT, Ids::LOCAL_TEMPERATURE, 5800),
        value(2, Ids::THERMOSTAT, Ids::OCCUPIED_HEATING_SETPOINT, 5800),
        value(2, Ids::THERMOSTAT, Ids::FEATURE_MAP, 1),
        value(3, Ids::DESCRIPTOR, Ids::DEVICE_TYPE_LIST, types(0x050F)),
        value(3, Ids::THERMOSTAT, Ids::LOCAL_TEMPERATURE, nil),
        value(3, Ids::THERMOSTAT, Ids::OCCUPIED_HEATING_SETPOINT, 5800),
        value(3, Ids::THERMOSTAT, Ids::FEATURE_MAP, 1),
        value(4, Ids::DESCRIPTOR, Ids::DEVICE_TYPE_LIST, types(0x0510)),
      ])
      devices = DeviceModel.devices(data)
      devices.size.should eq 1
      device = devices.first
      device.endpoint.should eq 2
      device.parts.should eq [3_u16, 4_u16]
      device.name.should eq "Hot water"
      device.types.should eq ["Thermostat", "Water heater"]
      device.responding?.should be_true
      device.thermostat.try(&.local_temperature).should eq 58.0
    end

    it "reads a video player with its keypad" do
      data = DeviceModel::Values.new([
        value(2, Ids::DESCRIPTOR, Ids::DEVICE_TYPE_LIST, types(0x0028, 0x0013)),
        value(2, Ids::BRIDGED_DEVICE_BASIC_INFORMATION, Ids::NODE_LABEL, "Frame TV"),
        value(2, Ids::ON_OFF, Ids::ON_OFF_ATT, true),
        value(2, Ids::MEDIA_PLAYBACK, Ids::CURRENT_STATE, 1),
        value(2, Ids::KEYPAD_INPUT, Ids::FEATURE_MAP, 5),
      ])
      device = DeviceModel.devices(data).first
      device.types.should eq ["Video player"]
      device.on_off.should be_true
      device.media.try(&.state).should eq "paused"
      keypad = device.keypad.should_not be_nil
      keypad.navigation?.should be_true
      keypad.location?.should be_false
      keypad.numbers?.should be_true
      device.controls.should be_empty
      device.layout.should be_nil
    end

    it "keeps a device's labelled parts as its controls" do
      devices = DeviceModel.devices(DeviceModel::Values.new(tv_controls))
      devices.size.should eq 1
      device = devices.first
      device.name.should eq "Frame TV Controls"
      device.parts.should eq [4_u16, 5_u16, 6_u16]
      device.controls.map(&.name).should eq ["Power", "Mute", "Volume Up"]
      device.controls.map(&.on_off).should eq [true, false, false]
      # a control's state isn't the device's
      device.on_off.should be_nil
      device.types.should be_empty
      device.find(5_u16).try(&.name).should eq "Mute"

      layout = device.layout.should_not be_nil
      layout.source.should eq "auto"
      layout.columns.should eq 3
      layout.cells.map { |cell| {cell.endpoint, cell.row, cell.column} }.should eq [{4, 1, 1}, {5, 1, 2}, {6, 1, 3}]
    end

    it "names a control from a tag's label when it has no fixed label" do
      data = DeviceModel::Values.new([
        value(3, Ids::DESCRIPTOR, Ids::DEVICE_TYPE_LIST, types(0x0013)),
        value(3, Ids::DESCRIPTOR, Ids::PARTS_LIST, [4]),
        value(3, Ids::BRIDGED_DEVICE_BASIC_INFORMATION, Ids::NODE_LABEL, "Remote"),
        value(4, Ids::DESCRIPTOR, Ids::DEVICE_TYPE_LIST, types(0x0103)),
        value(4, Ids::DESCRIPTOR, Ids::TAG_LIST, [
          {"0" => nil, "1" => 8, "2" => 5, "3" => "2"},
          {"0" => 0xFFF1, "1" => 1, "2" => 1, "3" => "Art Mode"},
        ]),
        value(4, Ids::ON_OFF, Ids::ON_OFF_ATT, false),
      ])
      DeviceModel.devices(data).first.controls.map(&.name).should eq ["Art Mode"]
    end

    it "reads a doorbell, its motion sensor and battery" do
      data = DeviceModel::Values.new([
        value(2, Ids::DESCRIPTOR, Ids::DEVICE_TYPE_LIST, types(0x0148, 0x0013)),
        value(2, Ids::BRIDGED_DEVICE_BASIC_INFORMATION, Ids::NODE_LABEL, "Front Door"),
        value(2, Ids::SWITCH, Ids::CURRENT_POSITION, 0),
        value(3, Ids::DESCRIPTOR, Ids::DEVICE_TYPE_LIST, types(0x0107, 0x0011, 0x0013)),
        value(3, Ids::BRIDGED_DEVICE_BASIC_INFORMATION, Ids::NODE_LABEL, "Front Door Motion"),
        value(3, Ids::OCCUPANCY_SENSING, Ids::OCCUPANCY, 1),
        value(3, Ids::POWER_SOURCE, Ids::BAT_PERCENT_REMAINING, 164),
        value(3, Ids::POWER_SOURCE, Ids::BAT_CHARGE_LEVEL, 0),
      ])
      doorbell, sensor = DeviceModel.devices(data)
      doorbell.types.should eq ["Doorbell"]
      doorbell.button.try(&.pressed?).should be_false
      doorbell.button.try(&.last_pressed).should be_nil
      sensor.occupancy.should be_true
      sensor.battery.try(&.percent).should eq 82.0
      sensor.battery.try(&.level).should eq "ok"

      pressed = Time.utc(2026, 12, 20, 8, 30)
      DeviceModel.record_presses([doorbell, sensor], {2_u16 => pressed})
      doorbell.button.try(&.last_pressed).should eq pressed.to_unix
    end
  end

  describe DeviceLayout do
    it "places controls by their row and column tags" do
      controls = [
        control(4, "Up", position(5, "1"), position(6, "2")),
        control(5, "Left", position(5, "2"), position(6, "1")),
        control(6, "OK", position(5, "2"), position(6, "2")),
        control(7, "Right", position(5, "2"), position(6, "3")),
        control(8, "Down", position(5, "3"), position(6, "2")),
      ]
      layout = DeviceLayout.arrange(controls)
      layout.source.should eq "tags"
      layout.columns.should eq 3
      layout.rows.should eq 3
      cells(layout).should eq({4 => {1, 2}, 5 => {2, 1}, 6 => {2, 2}, 7 => {2, 3}, 8 => {3, 2}})
    end

    it "fills rows in order when controls only say their row" do
      controls = [
        control(4, "Power", position(5, "1")),
        control(5, "Play", position(5, "2")),
        control(6, "Pause", position(5, "2")),
        control(7, "Mute", position(5, "1")),
      ]
      cells(DeviceLayout.arrange(controls)).should eq({4 => {1, 1}, 7 => {1, 2}, 5 => {2, 1}, 6 => {2, 2}})
    end

    it "places controls by left, right, top and bottom" do
      layout = DeviceLayout.arrange([
        control(4, "On", position(2)),
        control(5, "Off", position(3)),
      ])
      layout.source.should eq "tags"
      layout.columns.should eq 1
      cells(layout).should eq({4 => {1, 1}, 5 => {2, 1}})

      layout = DeviceLayout.arrange([
        control(4, "Down", position(0)),
        control(5, "Up", position(1)),
      ])
      layout.columns.should eq 2
      cells(layout).should eq({4 => {1, 1}, 5 => {1, 2}})
    end

    it "lays out the Samsung bridge's controls like a remote" do
      layout = DeviceLayout.arrange([
        control(4, "Power", position(2), position(0)),
        control(5, "Mute", position(4)),
        control(6, "Play", position(3), position(0)),
        control(7, "Pause", position(3), position(1)),
        control(8, "Volume Up", position(1)),
        control(9, "Volume Down", position(0)),
        control(10, "Art Mode", position(2), position(1)),
      ])
      layout.columns.should eq 3
      layout.rows.should eq 3
      cells(layout).should eq({
        4 => {1, 1}, 10 => {1, 3},
        9 => {2, 1}, 5 => {2, 2}, 8 => {2, 3},
        6 => {3, 1}, 7 => {3, 3},
      })
    end

    it "orders untagged controls by their number tag" do
      controls = [
        control(4, "Second", DeviceModel::Tag.new(nil, 7_i64, 2_i64, nil)),
        control(5, "First", DeviceModel::Tag.new(nil, 7_i64, 1_i64, nil)),
      ]
      layout = DeviceLayout.arrange(controls)
      layout.source.should eq "auto"
      cells(layout).should eq({5 => {1, 1}, 4 => {1, 2}})
    end

    it "stores an arrangement and applies it over the device's own layout" do
      device = DeviceModel.devices(DeviceModel::Values.new(tv_controls)).first
      arrangement = DeviceLayout::Arrangement.new(2, [
        DeviceModel::Cell.new(6_u16, 1, 1),
        DeviceModel::Cell.new(4_u16, 2, 2),
      ])
      DeviceLayout.store("spec-bridge", device, arrangement)
      DeviceLayout.apply("spec-bridge", [device])

      layout = device.layout.should_not be_nil
      layout.source.should eq "custom"
      layout.columns.should eq 2
      # Mute wasn't placed, so it takes the first free cell
      cells(layout).should eq({6 => {1, 1}, 5 => {1, 2}, 4 => {2, 2}})

      DeviceLayout.store("spec-bridge", device, nil)
      DeviceLayout.stored("spec-bridge", device).should be_nil
    end

    it "rejects an arrangement that can't be laid out" do
      device = DeviceModel.devices(DeviceModel::Values.new(tv_controls)).first
      cell = ->(endpoint : Int32, row : Int32, column : Int32) { DeviceModel::Cell.new(endpoint.to_u16, row, column) }
      {
        DeviceLayout::Arrangement.new(0, [] of DeviceModel::Cell),
        DeviceLayout::Arrangement.new(2, [cell.call(9, 1, 1)]),
        DeviceLayout::Arrangement.new(2, [cell.call(4, 1, 3)]),
        DeviceLayout::Arrangement.new(2, [cell.call(4, 1, 1), cell.call(5, 1, 1)]),
        DeviceLayout::Arrangement.new(2, [cell.call(4, 1, 1), cell.call(4, 1, 2)]),
      }.each do |arrangement|
        expect_raises(DeviceLayout::Invalid) { DeviceLayout.store("spec-bridge", device, arrangement) }
      end
      DeviceLayout.stored("spec-bridge", device).should be_nil
    end
  end
end
