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
    # whether auto-update also updates the manager itself, after the bridges.
    # Leave out to keep it as it is
    getter manager : Bool? = nil

    def initialize(@auto_update = nil, @manager = nil)
    end
  end

  # turns auto-update on with a cron schedule, or off. Bridges with an update are
  # updated one at a time when it runs, and the images they replace are removed.
  @[AC::Route::PUT("/", body: :schedule)]
  def update(schedule : Schedule) : UpdateScheduler::State
    require_admin!
    bridges.updates.auto_update = schedule.auto_update
    schedule.manager.try { |enabled| bridges.updates.auto_update_manager = enabled }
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

  # updates the manager itself: downloads its newest image, then recreates its
  # container, which restarts the manager. Bridges keep running. Returns straight
  # away, the state's `manager.progress` shows how far it is until it restarts,
  # and `manager.error` why it failed if it did.
  @[AC::Route::POST("/manager")]
  def update_manager : UpdateScheduler::State
    require_admin!
    status = bridges.manager_update.status
    raise BridgeManager::Conflict.new("the manager is already updating") if bridges.manager_update.updating?
    unless status.can_update?
      raise BridgeManager::Conflict.new("the manager can't update itself here, it wasn't started with docker compose. Update it on the server")
    end
    bridges.updates.update_manager
    Fiber.yield
    bridges.updates.state
  end
end
