# Updates: checking bridges for newer images and commits, and updating them
# automatically on a schedule
class App::Updates < App::Authenticated
  base "/api/updates"

  getter bridges : BridgeManager { BridgeManager.instance }

  # the auto-update schedule, when bridges were last and are next checked, and
  # whether the manager itself has an update with the commands that apply it
  @[AC::Route::GET("/")]
  def index : UpdateScheduler::State
    bridges.updates.state
  end

  struct Schedule
    include JSON::Serializable

    # a cron line in the manager's time zone, like "0 3 * * *" for 3am every day.
    # Leave out or null to turn auto-update off
    getter auto_update : String? = nil

    def initialize(@auto_update = nil)
    end
  end

  # turns auto-update on with a cron schedule, or off. Bridges with an update are
  # updated one at a time when it runs, and the images they replace are removed.
  @[AC::Route::PUT("/", body: :schedule)]
  def update(schedule : Schedule) : UpdateScheduler::State
    require_admin!
    bridges.updates.auto_update = schedule.auto_update
    bridges.updates.state
  end

  # checks every bridge for a newer image or new commits now, rather than waiting
  # for the next check. Each bridge's status shows what it found.
  @[AC::MCP(behaviour: :idempotent)]
  @[AC::Route::POST("/check")]
  def check : Array(Bridge::Status)
    bridges.updates.check_all
    bridges.all.map(&.status)
  end

  # updates every bridge that has an update now, one at a time, the way
  # auto-update does. Returns straight away, bridge statuses show progress.
  @[AC::Route::POST("/apply")]
  def apply : UpdateScheduler::State
    require_admin!
    raise BridgeManager::Conflict.new("bridges are already updating") if bridges.updates.updating?
    spawn(name: "update all") { bridges.updates.auto_update }
    Fiber.yield
    bridges.updates.state
  end
end
