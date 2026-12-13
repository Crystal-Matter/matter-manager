require "./spec_helper"

private def value(endpoint : Int32, cluster : UInt32, attribute : UInt32, json) : App::MatterController::AttributeValue
  App::MatterController::AttributeValue.new(endpoint.to_u16, cluster, attribute, JSON.parse(json.to_json))
end

private def types(*ids : Int32) : Array(Hash(String, Int32))
  ids.map { |id| {"0" => id, "1" => 1} }.to_a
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
  end
end
