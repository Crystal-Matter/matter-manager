require "./spec_helper"

module App
  describe ComposeOverride do
    it "leaves bridges alone without a driver, and refuses none" do
      ComposeOverride.driver(nil).should be_nil
      ComposeOverride.driver(" ").should be_nil
      ComposeOverride.driver("none").should be_nil
      ComposeOverride.driver("journald").should eq "journald"
      ComposeOverride.content("daikin_ac-matter", "daikin_ac-matter", nil, {} of String => String).should be_nil
    end

    it "parses options" do
      ComposeOverride.parse_options("max-size=1m, max-file=3").should eq({"max-size" => "1m", "max-file" => "3"})
      ComposeOverride.parse_options(nil).should be_empty
      expect_raises(ArgumentError, "max-size must be key=value") { ComposeOverride.parse_options("max-size") }
    end

    it "replaces the bridge's logging, tagging journald entries with the bridge" do
      yaml = ComposeOverride.content("daikin_ac-matter", "daikin", "journald", {} of String => String).to_s
      yaml.should contain "logging: !override"
      # the !override tag is compose's, YAML.parse keeps the mapping underneath
      logging = YAML.parse(yaml)["services"]["daikin_ac-matter"]["logging"]
      logging["driver"].should eq "journald"
      logging["options"].as_h.should eq({YAML::Any.new("tag") => YAML::Any.new("daikin")})
    end

    it "caps disk drivers at 5 MB unless options are given" do
      capped = YAML.parse(ComposeOverride.content("tuya-matter", "tuya-matter", "json-file", {} of String => String).to_s)
      capped["services"]["tuya-matter"]["logging"]["options"]["max-size"].should eq "2500k"

      given = YAML.parse(ComposeOverride.content("tuya-matter", "tuya-matter", "local", {"max-size" => "1m"}).to_s)
      given["services"]["tuya-matter"]["logging"]["options"].as_h.size.should eq 1
    end

    it "caps a bridge that leaves logging to Docker, and leaves one that sets it alone" do
      ComposeOverride.sets_logging?("services:\n  tuya:\n    image: x\n", "tuya").should be_false
      ComposeOverride.sets_logging?("services:\n  tuya:\n    logging:\n      driver: local\n", "tuya").should be_true
      # nothing to go on, so the manager doesn't override
      ComposeOverride.sets_logging?("services:\n  other:\n    image: x\n", "tuya").should be_true
      ComposeOverride.sets_logging?("services: [", "tuya").should be_true

      ComposeOverride.content("tuya", "tuya", nil, {} of String => String, bridge_sets_logging: true).should be_nil
      capped = YAML.parse(ComposeOverride.content("tuya", "tuya", nil, {"max-size" => "9m"}, bridge_sets_logging: false).to_s)
      logging = capped["services"]["tuya"]["logging"]
      logging["driver"].should eq "local"
      # BRIDGE_LOG_OPTIONS only applies with BRIDGE_LOG_DRIVER
      logging["options"]["max-size"].should eq "2500k"
      logging["options"]["max-file"].should eq "2"

      # BRIDGE_LOG_DRIVER wins either way
      journald = YAML.parse(ComposeOverride.content("tuya", "tuya", "journald", {} of String => String, bridge_sets_logging: true).to_s)
      journald["services"]["tuya"]["logging"]["driver"].should eq "journald"
    end
  end
end
