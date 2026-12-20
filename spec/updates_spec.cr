require "./spec_helper"

private def image(id : String, *digests : String) : App::Docker::Image
  App::Docker::Image.from_json({Id: id, RepoTags: [] of String, RepoDigests: digests.to_a}.to_json)
end

module App
  describe Docker do
    it "splits references into repository and tag" do
      Docker.split_tag("stakach/daikin_ac-matter").should eq({"stakach/daikin_ac-matter", "latest"})
      Docker.split_tag("stakach/daikin_ac-matter:1.2").should eq({"stakach/daikin_ac-matter", "1.2"})
      Docker.split_tag("registry.local:5000/team/bridge").should eq({"registry.local:5000/team/bridge", "latest"})
      Docker.split_tag("registry.local:5000/team/bridge:v2").should eq({"registry.local:5000/team/bridge", "v2"})
      Docker.repository("docker.io/library/alpine:3.23").should eq "alpine"
      Docker.repository("docker.io/stakach/tuya-matter:latest").should eq "stakach/tuya-matter"
    end
  end

  describe UpdateStatus do
    repository = "stakach/daikin_ac-matter"
    pulled = image("sha256:local", "docker.io/stakach/daikin_ac-matter@sha256:aaa")

    it "is up to date when the registry, host and container agree" do
      status = UpdateStatus.decide(repository, pulled, "sha256:aaa", "sha256:local", "c1", "c1")
      status.available?.should be_false
      status.current_digest.should eq "sha256:aaa"
    end

    it "finds a newer image in the registry" do
      status = UpdateStatus.decide(repository, pulled, "sha256:bbb", "sha256:local", "c1", "c1")
      status.available?.should be_true
      status.reasons.should eq ["A newer image is available"]
      status.latest_digest.should eq "sha256:bbb"
    end

    it "finds a downloaded image the container doesn't run yet" do
      status = UpdateStatus.decide(repository, pulled, "sha256:aaa", "sha256:previous", "c1", "c1")
      status.reasons.should eq ["A downloaded image isn't running yet"]
    end

    it "finds new commits" do
      UpdateStatus.decide(repository, pulled, "sha256:aaa", nil, "c1", "c2").reasons.should eq ["The repository has new commits"]
    end

    it "doesn't guess when the registry or remote can't be reached" do
      status = UpdateStatus.decide(repository, pulled, nil, "sha256:local", "c1", nil, "Couldn't check")
      status.available?.should be_false
      status.error.should eq "Couldn't check"
      # a bridge that hasn't started yet has nothing to update
      UpdateStatus.decide(repository, nil, "sha256:bbb", nil, nil, nil).available?.should be_false
    end
  end

  describe Bridge do
    it "reads the remote commit for a branch, tag or the default branch" do
      output = "c0\tHEAD\nc1\trefs/heads/main\nt1\trefs/tags/v1\nc2\trefs/tags/v1^{}\n"
      Bridge.remote_commit(output, nil).should eq "c0"
      Bridge.remote_commit(output, "main").should eq "c1"
      Bridge.remote_commit(output, "v1").should eq "c2"
      Bridge.remote_commit(output, "other").should be_nil
    end
  end

  describe UpdateScheduler do
    it "accepts five field schedules and shortcuts" do
      UpdateScheduler.normalise(" 0  3 * * * ").should eq "0 3 * * *"
      UpdateScheduler.normalise("@weekly").should eq "@weekly"
      UpdateScheduler.normalise("").should be_nil
    end

    it "rejects schedules cron can't read and ones that run too often" do
      expect_raises(ArgumentError, "five fields") { UpdateScheduler.normalise("0 3 * *") }
      expect_raises(ArgumentError, "five fields") { UpdateScheduler.normalise("*/5 * * * * *") }
      expect_raises(ArgumentError, "isn't a schedule") { UpdateScheduler.normalise("61 3 * * *") }
      expect_raises(ArgumentError, "every 15 minutes") { UpdateScheduler.normalise("*/5 * * * *") }
    end

    it "saves the schedule and cancels the previous one when it changes" do
      scheduler = UpdateScheduler.new(BridgeManager.instance, Time::Location.load("Australia/Sydney"))
      scheduler.auto_update = "0 3 * * *"
      first = scheduler.cron_task.should_not be_nil
      Setting[UpdateScheduler::CRON_SETTING]?.should eq "0 3 * * *"
      scheduler.state.next_update.should eq first.next_scheduled
      scheduler.state.time_zone.should eq "Australia/Sydney"

      scheduler.auto_update = "30 4 * * 0"
      second = scheduler.cron_task.should_not be_nil
      first.next_scheduled.should be_nil # cancelled
      second.next_scheduled.try(&.to_local_in(Time::Location.load("Australia/Sydney")).hour).should eq 4

      # an invalid schedule leaves the current one running
      expect_raises(ArgumentError) { scheduler.auto_update = "bogus" }
      scheduler.cron_task.should be second
      Setting[UpdateScheduler::CRON_SETTING]?.should eq "30 4 * * 0"

      scheduler.auto_update = nil
      scheduler.cron_task.should be_nil
      second.next_scheduled.should be_nil
      Setting[UpdateScheduler::CRON_SETTING]?.should be_nil
      scheduler.state.next_update.should be_nil
    ensure
      scheduler.try &.stop
    end
  end

  describe Updates do
    client = AC::SpecHelper.client

    it "lets admins set the schedule and rejects invalid ones" do
      _admin, secret = FIRST_ADMIN
      _viewer, viewer_secret = SpecSupport.user("update-viewer")

      response = client.get("/api/updates", headers: SpecSupport.headers(viewer_secret))
      response.status_code.should eq 200
      JSON.parse(response.body)["check_interval"].as_i.should eq 360

      client.put("/api/updates", body: {auto_update: "0 3 * * *"}.to_json, headers: SpecSupport.headers(viewer_secret)).status_code.should eq 403

      response = client.put("/api/updates", body: {auto_update: "*/1 * * * *"}.to_json, headers: SpecSupport.headers(secret))
      response.status_code.should eq 400
      JSON.parse(response.body)["error"].as_s.should contain "every 15 minutes"

      response = client.put("/api/updates", body: {auto_update: "0 3 * * *"}.to_json, headers: SpecSupport.headers(secret))
      response.status_code.should eq 200
      state = JSON.parse(response.body)
      state["auto_update"].should eq "0 3 * * *"
      state["next_update"].as_i64.should be > Time.utc.to_unix
      state["auto_update_manager"].as_bool.should be_false

      # the manager is left out of auto-update until it's asked for, and a
      # schedule saved without saying keeps the choice
      response = client.put("/api/updates", body: {auto_update: "0 3 * * *", manager: true}.to_json, headers: SpecSupport.headers(secret))
      JSON.parse(response.body)["auto_update_manager"].as_bool.should be_true
      response = client.put("/api/updates", body: {auto_update: "0 3 * * *"}.to_json, headers: SpecSupport.headers(secret))
      JSON.parse(response.body)["auto_update_manager"].as_bool.should be_true
      response = client.put("/api/updates", body: {auto_update: "0 3 * * *", manager: false}.to_json, headers: SpecSupport.headers(secret))
      JSON.parse(response.body)["auto_update_manager"].as_bool.should be_false

      # the specs don't run in a container compose started
      client.post("/api/updates/manager", headers: SpecSupport.headers(viewer_secret)).status_code.should eq 403
      response = client.post("/api/updates/manager", headers: SpecSupport.headers(secret))
      response.status_code.should eq 409
      JSON.parse(response.body)["error"].as_s.should contain "can't update itself"

      response = client.put("/api/updates", body: {auto_update: nil}.to_json, headers: SpecSupport.headers(secret))
      JSON.parse(response.body)["auto_update"].raw.should be_nil
    end
  end
end
