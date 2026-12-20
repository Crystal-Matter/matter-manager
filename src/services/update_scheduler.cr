require "tasker"

module App
  # Checks every bridge for updates on an interval, and updates the ones that have
  # one on a cron schedule when auto-update is on
  class UpdateScheduler
    Log = App::Log.for("updates")

    CRON_SETTING = "auto_update_cron"
    # "true" when auto-update updates the manager too, after the bridges
    MANAGER_SETTING = "auto_update_manager"

    # runs closer together than this would hit registry rate limits for nothing
    MINIMUM_GAP = 15.minutes

    # The update settings and what the scheduler is doing
    @[JSON::Serializable::Options(emit_nulls: true)]
    struct State
      include JSON::Serializable

      # the cron line bridges are updated on, nil when auto-update is off
      getter auto_update : String?
      # when auto-update next runs, in the time zone below
      @[JSON::Field(converter: Time::EpochConverter)]
      getter next_update : Time?
      # whether auto-update also updates the manager itself
      getter? auto_update_manager : Bool
      # how often bridges are checked for updates, in minutes
      getter check_interval : Int32
      @[JSON::Field(converter: Time::EpochConverter)]
      getter last_check : Time?
      @[JSON::Field(converter: Time::EpochConverter)]
      getter next_check : Time?
      # the time zone cron lines are read in, set with TZ
      getter time_zone : String
      getter? checking : Bool
      getter? updating : Bool
      # whether the manager itself has an update, and how to apply it
      getter manager : ManagerUpdate::Status

      def initialize(@auto_update, @next_update, @auto_update_manager, @check_interval, @last_check, @next_check, @time_zone, @checking, @updating, @manager)
      end
    end

    getter last_check : Time? = nil
    getter? checking = false
    getter? updating = false

    # the running auto-update schedule
    getter cron_task : Tasker::CRON(Nil)? = nil
    @check_task : Tasker::Repeat(Nil)? = nil
    @lock = Mutex.new
    @check_lock = Mutex.new
    @update_lock = Mutex.new

    def initialize(@manager : BridgeManager, @location : Time::Location = Time::Location.local)
    end

    # Starts checking for updates, and auto-updating when it's on
    def start(first_check : Time::Span = 1.minute) : Nil
      @manager.manager_update.on_change = -> { publish }
      @check_task = Tasker.every(UPDATE_CHECK_INTERVAL) { spawn { check_all }; nil }
      Tasker.in(first_check) { spawn { check_all }; nil }
      begin
        schedule(Setting[CRON_SETTING]?)
      rescue error : ArgumentError
        Log.error { "auto-update is off, its schedule is invalid: #{error.message}" }
      end
    end

    def state : State
      State.new(
        auto_update: Setting[CRON_SETTING]?,
        next_update: @cron_task.try(&.next_scheduled),
        auto_update_manager: auto_update_manager?,
        check_interval: UPDATE_CHECK_INTERVAL.total_minutes.to_i,
        last_check: @last_check,
        next_check: @check_task.try(&.next_scheduled),
        time_zone: @location.name,
        checking: checking?,
        updating: updating?,
        manager: @manager.manager_update.status,
      )
    end

    # Saves the auto-update schedule and replaces the running one. nil turns
    # auto-update off.
    def auto_update=(line : String?) : String?
      line = line.try { |text| UpdateScheduler.normalise(text) }
      schedule(line)
      Setting[CRON_SETTING] = line
    end

    def auto_update_manager? : Bool
      Setting[MANAGER_SETTING]? == "true"
    end

    def auto_update_manager=(enabled : Bool) : Bool
      Setting[MANAGER_SETTING] = enabled ? "true" : nil
      enabled
    end

    # Updates the manager itself. Returns once the update has started.
    def update_manager : Nil
      @manager.manager_update.apply
    end

    # Checks a cron line, returning it tidied. Raises ArgumentError for lines
    # cron can't read and for schedules that run too often.
    def self.normalise(line : String, location : Time::Location = Time::Location.local, what : String = "updates") : String?
      line = line.strip.split(/\s+/).join(' ')
      return if line.empty?
      unless line.starts_with?('@') || line.split(' ').size == 5
        raise ArgumentError.new("a schedule has five fields: minute, hour, day of the month, month and day of the week")
      end
      runs = begin
        cron = CronParser.new(line)
        times = [cron.next(Time.local(location))]
        4.times { times << cron.next(times.last) }
        times
      rescue ArgumentError
        # some invalid values, like minute 61, only fail once cron works out a time
        raise ArgumentError.new("#{line} isn't a schedule cron can read")
      end
      if runs.each_cons_pair.any? { |first, second| second - first < MINIMUM_GAP }
        raise ArgumentError.new("#{what} can run at most every #{MINIMUM_GAP.total_minutes.to_i} minutes")
      end
      line
    end

    # Cancels the running schedule before starting the new one, so a changed
    # schedule never leaves the old one running too
    private def schedule(line : String?) : Nil
      @lock.synchronize do
        @cron_task.try &.cancel
        @cron_task = nil
        if line
          UpdateScheduler.normalise(line, @location)
          @cron_task = Tasker.cron(line, @location) { spawn { auto_update }; nil }
          Log.info { "auto-update runs on #{line}, next at #{@cron_task.try(&.next_scheduled)}" }
        else
          Log.info { "auto-update is off" }
        end
      end
    end

    def stop : Nil
      @lock.synchronize do
        @cron_task.try &.cancel
        @cron_task = nil
        @check_task.try &.cancel
        @check_task = nil
      end
    end

    # Checks every bridge that isn't busy. A check already running is waited for
    # rather than run twice.
    def check_all : Nil
      @check_lock.synchronize do
        @checking = true
        publish
        @manager.all.each do |bridge|
          next if bridge.operation || bridge.manifest.nil?
          status = bridge.check_update
          Log.info { "#{bridge.id}: #{status.reasons.join(", ")}" } if status.available?
          Log.warn { "#{bridge.id}: #{status.error}" } if status.error
        rescue error
          Log.warn(exception: error) { "#{bridge.id}: update check failed" }
        end
        begin
          @manager.manager_update.check
        rescue error
          Log.warn(exception: error) { "the manager's update check failed" }
        end
        @last_check = Time.utc
      ensure
        @checking = false
        publish
      end
    end

    # Updates every bridge with an update, one at a time
    def auto_update : Nil
      busy = @update_lock.synchronize do
        next true if @updating
        @updating = true
        false
      end
      return if busy
      begin
        check_all
        @manager.all.each do |bridge|
          next unless bridge.update_status.try(&.available?)
          Log.info { "auto-updating #{bridge.id}" }
          bridge.update(wait: true)
        rescue error
          Log.warn(exception: error) { "#{bridge.id}: auto-update failed" }
        end
        # last, as it restarts the manager
        update = @manager.manager_update
        if auto_update_manager? && update.status.can_update? && update.status.update.try(&.available?)
          Log.info { "auto-updating the manager" }
          update.apply(wait: true)
        end
      rescue error : ManagerUpdate::Unavailable
        Log.warn { "the manager's auto-update didn't run: #{error.message}" }
      ensure
        @updating = false
        publish
      end
    end

    private def publish : Nil
      @manager.hub.publish("updates", state)
    end
  end
end
