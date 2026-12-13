# Backups of the manager and its bridges: making, downloading and restoring them,
# and automatic backups on a schedule
class App::Backups < App::Authenticated
  base "/api/backups"

  getter bridges : BridgeManager { BridgeManager.instance }

  def backups : BackupStore
    bridges.backups
  end

  # the backups, newest first, and the automatic backup schedule
  @[AC::Route::GET("/")]
  def index : BackupStore::State
    backups.state
  end

  struct Schedule
    include JSON::Serializable

    # a cron line in the manager's time zone, like "0 2 * * *" for 2am every day.
    # Leave out or null to turn automatic backups off
    getter schedule : String? = nil
    # how many automatic backups to keep, from 1 to 100. Older ones are removed,
    # backups made by hand are kept until they're deleted
    getter keep : Int32? = nil

    def initialize(@schedule = nil, @keep = nil)
    end
  end

  # turns automatic backups on with a cron schedule, or off, and sets how many to keep
  @[AC::Route::PUT("/", body: :schedule)]
  def update(schedule : Schedule) : BackupStore::State
    require_admin!
    backups.configure(schedule.schedule, schedule.keep)
    backups.state
  end

  # backs up the manager and every bridge now, while they keep running: people,
  # tokens, settings, the Matter fabric and each bridge's configuration and Matter
  # state. Restoring it on any server keeps every pairing with home controllers.
  @[AC::Route::POST("/", status_code: HTTP::Status::CREATED)]
  def create : BackupStore::Backup
    require_admin!
    backups.create("manual")
  end

  # downloads a backup. It holds device keys and other secrets
  @[AC::MCP(hide: true)]
  @[AC::Route::GET("/:name/download")]
  def download(
    @[AC::Param::Info(description: "the backup's file name")]
    name : String,
  ) : Nil
    require_admin!
    path = backups.path(name)
    response.content_type = name.ends_with?(".zip") ? "application/zip" : "application/gzip"
    response.headers["Content-Disposition"] = %(attachment; filename="#{name}")
    response.headers["Cache-Control"] = "no-store"
    response.content_length = File.size(path)
    File.open(path) { |file| IO.copy(file, response) }
    @__render_called__ = true
  end

  # deletes a backup
  @[AC::Route::DELETE("/:name", status_code: HTTP::Status::NO_CONTENT)]
  def destroy(
    @[AC::Param::Info(description: "the backup's file name")]
    name : String,
  ) : Nil
    require_admin!
    backups.delete(name)
  end

  # replaces the manager's people, settings and bridges with a backup's, then
  # restarts the manager to finish. The current state is backed up first. Bridges
  # that were running when the backup was made start again afterwards.
  @[AC::Route::POST("/:name/restore", status_code: HTTP::Status::ACCEPTED)]
  def restore(
    @[AC::Param::Info(description: "the backup's file name")]
    name : String,
  ) : BackupStore::State
    require_admin!
    backups.restore(name)
  end

  # restores an uploaded backup, a .zip from this page or a .tar.gz from
  # backup.sh, sent as the request body. It's kept with the other backups.
  @[AC::MCP(hide: true)]
  @[AC::Route::POST("/restore", status_code: HTTP::Status::ACCEPTED)]
  def upload : BackupStore::State
    require_admin!
    body = request.body || raise BackupStore::Invalid.new("send the backup file as the request body")
    backups.restore_upload(body)
  end
end
