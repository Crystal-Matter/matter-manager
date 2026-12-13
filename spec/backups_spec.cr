require "./spec_helper"

private def store : App::BackupStore
  App::BridgeManager.instance.backups
end

private def zip_entries(path : String) : Array(String)
  output = IO::Memory.new
  Process.run("unzip", ["-Z1", path], output: output)
  output.to_s.lines
end

module App
  describe BackupInfo do
    it "reads and writes key=value lines" do
      info = BackupInfo.parse("format=1\ncreated=2026-12-13T00:43:49Z\nrunning=daikin tuya\n\nnot a value\n")
      info.format.should eq 1
      info.running.should eq ["daikin", "tuya"]
      BackupInfo.parse(info.to_s).values.should eq info.values
      BackupInfo.parse("running=\n").running.should be_empty
    end
  end

  describe StagedRestore do
    it "swaps the staged files in, keeping the backups" do
      root = File.join(SPEC_HOME, "staged-#{Random::Secure.hex(4)}")
      home = File.join(root, "home")
      staging = File.join(home, ".restore")
      Dir.mkdir_p(File.join(home, "manager"))
      Dir.mkdir_p(File.join(home, "bridges", "gone"))
      Dir.mkdir_p(File.join(home, "backups"))
      File.write(File.join(home, "manager", "manager.db"), "current")
      File.write(File.join(home, "backups", "kept.zip"), "backup")
      source = File.join(staging, "matter-backup", "home")
      Dir.mkdir_p(File.join(source, "manager"))
      Dir.mkdir_p(File.join(source, "bridges", "daikin"))
      File.write(File.join(source, "manager", "manager.db"), "restored")
      File.write(File.join(staging, "matter-backup", "backup-info"), "format=1\nrunning=daikin\n")

      StagedRestore.apply(home, staging).should be_false
      File.touch(File.join(staging, StagedRestore::READY))
      StagedRestore.apply(home, staging).should be_true

      File.read(File.join(home, "manager", "manager.db")).should eq "restored"
      Dir.children(File.join(home, "bridges")).should eq ["daikin"]
      File.read(File.join(home, "backups", "kept.zip")).should eq "backup"
      File.exists?(staging).should be_false
      StagedRestore.running.should eq ["daikin"]
    ensure
      FileUtils.rm_rf(root) if root
    end

    it "finishes an interrupted swap without losing the staged files" do
      root = File.join(SPEC_HOME, "staged-#{Random::Secure.hex(4)}")
      home = File.join(root, "home")
      staging = File.join(home, ".restore")
      source = File.join(staging, "matter-backup", "home")
      # the current files were removed and the manager directory moved in already
      Dir.mkdir_p(File.join(home, "manager"))
      Dir.mkdir_p(File.join(source, "bridges", "daikin"))
      File.write(File.join(staging, "matter-backup", "backup-info"), "format=1\n")
      File.touch(File.join(staging, StagedRestore::READY))
      File.touch(File.join(staging, StagedRestore::CLEARED))

      StagedRestore.apply(home, staging).should be_true
      Dir.children(home).sort.should eq ["bridges", "manager"]
    ensure
      FileUtils.rm_rf(root) if root
    end
  end

  describe BackupStore do
    it "backs up the manager's home, with a snapshot of the database" do
      Setting["spec.backup"] = "kept"
      backup = store.create("manual")
      backup.name.should match BackupStore::NAME_PATTERN
      backup.kind.should eq "manual"
      path = store.path(backup.name)
      File.info(path).permissions.value.should eq 0o600

      entries = zip_entries(path)
      entries.should contain "matter-backup/backup-info"
      entries.should contain "matter-backup/home/manager/manager.db"
      entries.any?(&.starts_with?("matter-backup/home/backups")).should be_false

      output = IO::Memory.new
      Process.run("unzip", ["-p", path, "matter-backup/backup-info"], output: output)
      info = BackupInfo.parse(output.to_s)
      info.format.should eq 1
      info.values["manager_home"].should eq MANAGER_HOME

      # the snapshot is a whole database holding the settings
      work = File.join(SPEC_HOME, "unzipped-#{Random::Secure.hex(4)}")
      Process.run("unzip", ["-q", path, "-d", work])
      DB.open("sqlite3://#{work}/matter-backup/home/manager/manager.db") do |db|
        db.scalar("SELECT value FROM settings WHERE key = 'spec.backup'").should eq "kept"
      end
      store.list.first.name.should eq backup.name
    ensure
      FileUtils.rm_rf(work) if work
      store.delete(backup.name) if backup
    end

    it "keeps only the newest automatic backups" do
      store.configure(nil, 2)
      made = Array.new(3) { store.create("automatic") }
      manual = store.create("manual")
      store.prune
      kinds = store.list.map { |backup| {backup.name, backup.kind} }
      kinds.count { |_name, kind| kind == "automatic" }.should eq 2
      kinds.map(&.first).should_not contain made.first.name
      kinds.map(&.first).should contain manual.name
    ensure
      store.list.each { |backup| store.delete(backup.name) }
      store.configure(nil, BackupStore::DEFAULT_KEEP)
    end

    it "only finds backups by their own names" do
      expect_raises(BridgeManager::NotFound) { store.path("../manager/manager.db") }
      expect_raises(BridgeManager::NotFound) { store.path("matter-manager-20261213-010203-manual.zip") }
    end

    it "checks the schedule and the number to keep" do
      expect_raises(ArgumentError, /five fields/) { store.configure("every night") }
      expect_raises(ArgumentError, /at most every 15 minutes/) { store.configure("* * * * *") }
      expect_raises(ArgumentError, /between 1 and 100/) { store.configure(nil, 0) }
      store.configure("0 2 * * *", 7)
      store.state.schedule.should eq "0 2 * * *"
      store.state.keep.should eq 7
      store.cron_task.should_not be_nil
      store.configure(nil, BackupStore::DEFAULT_KEEP)
      store.cron_task.should be_nil
    end

    it "refuses an upload that isn't a backup, changing nothing" do
      expect_raises(ArgumentError, /isn't a matter-manager backup/) do
        store.restore_upload(IO::Memory.new("not a backup at all"))
      end
      File.exists?(RESTORE_PATH).should be_false
      store.restoring?.should be_false
      store.list.select { |backup| backup.kind == "uploaded" }.each { |backup| store.delete(backup.name) }
    end
  end

  describe Backups do
    client = AC::SpecHelper.client
    _admin, admin_token = FIRST_ADMIN
    _viewer, viewer_token = SpecSupport.user("backup viewer")

    it "lets anyone list backups but only admins make and download them" do
      client.get("/api/backups", headers: SpecSupport.headers(viewer_token)).status_code.should eq 200
      client.post("/api/backups", headers: SpecSupport.headers(viewer_token)).status_code.should eq 403

      response = client.post("/api/backups", headers: SpecSupport.headers(admin_token))
      response.status_code.should eq 201
      name = JSON.parse(response.body)["name"].as_s

      client.get("/api/backups/#{name}/download", headers: SpecSupport.headers(viewer_token)).status_code.should eq 403
      download = client.get("/api/backups/#{name}/download", headers: SpecSupport.headers(admin_token))
      download.status_code.should eq 200
      download.headers["Content-Disposition"].should eq %(attachment; filename="#{name}")
      download.body.to_slice[0, 4].should eq Bytes[0x50, 0x4b, 0x03, 0x04]

      state = JSON.parse(client.get("/api/backups", headers: SpecSupport.headers(admin_token)).body)
      state["backups"].as_a.map(&.["name"].as_s).should contain name
      state["keep"].as_i.should eq 5

      client.delete("/api/backups/#{name}", headers: SpecSupport.headers(admin_token)).status_code.should eq 204
      client.get("/api/backups/#{name}/download", headers: SpecSupport.headers(admin_token)).status_code.should eq 404
    end

    it "saves the automatic backup settings" do
      body = {schedule: "30 1 * * *", keep: 3}.to_json
      client.put("/api/backups", headers: SpecSupport.headers(viewer_token), body: body).status_code.should eq 403
      response = client.put("/api/backups", headers: SpecSupport.headers(admin_token), body: body)
      response.status_code.should eq 200
      JSON.parse(response.body)["schedule"].as_s.should eq "30 1 * * *"
      JSON.parse(response.body)["next_backup"].as_i?.should_not be_nil

      response = client.put("/api/backups", headers: SpecSupport.headers(admin_token), body: {schedule: "*/5 * * * *"}.to_json)
      response.status_code.should eq 400
      client.put("/api/backups", headers: SpecSupport.headers(admin_token), body: {schedule: nil, keep: 5}.to_json).status_code.should eq 200
    end
  end
end
