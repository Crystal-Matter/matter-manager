require "./spec_helper"

module App
  describe JSONSchema do
    schema = JSONSchema.parse(<<-JSON)
      {
        "type": "object",
        "required": ["air_conditioner"],
        "additionalProperties": false,
        "properties": {
          "poll_interval": {"type": "integer", "minimum": 5, "maximum": 3600},
          "air_conditioner": {
            "type": "array",
            "minItems": 1,
            "items": {
              "type": "object",
              "required": ["host"],
              "properties": {
                "host": {"type": "string", "minLength": 1},
                "key": {"type": "string", "pattern": "^\\\\d{13}$", "x-secret": true},
                "swing": {"enum": ["off", "vertical", "horizontal", "both"]}
              }
            }
          }
        }
      }
      JSON

    it "accepts a valid configuration" do
      value = JSON.parse(%({"poll_interval": 30, "air_conditioner": [{"host": "192.0.2.10", "key": "0123456789012", "swing": "both"}]}))
      schema.validate(value).should be_empty
    end

    it "reports every problem with its path" do
      value = JSON.parse(%({"poll_interval": 1, "extra": true, "air_conditioner": [{"key": "12", "swing": "sideways"}]}))
      schema.validate(value).should eq [
        "$.poll_interval: must be at least 5",
        "$.extra: isn't a known setting",
        "$.air_conditioner[0].host: is required",
        "$.air_conditioner[0].key: must match ^\\d{13}$",
        %($.air_conditioner[0].swing: must be one of "off", "vertical", "horizontal", "both"),
      ]
    end

    it "masks secrets and restores them by item identity" do
      stored = JSON.parse(%({"air_conditioner": [{"host": "192.0.2.10", "key": "0123456789012"}, {"host": "192.0.2.11", "key": "9999999999999"}]}))
      masked = schema.mask(stored)
      masked["air_conditioner"][0]["key"].should eq JSONSchema::MASK
      masked["air_conditioner"][1]["host"].should eq "192.0.2.11"

      # the list was reordered and a unit added, masked keys come back from the unit with the same host
      edited = JSON.parse(%({"air_conditioner": [{"host": "192.0.2.11", "key": "********"}, {"host": "192.0.2.12", "key": "1111111111111"}, {"host": "192.0.2.10", "key": "********"}]}))
      restored = schema.unmask(edited, stored)
      restored["air_conditioner"].as_a.map(&.["key"].as_s).should eq ["9999999999999", "1111111111111", "0123456789012"]
    end
  end
end
