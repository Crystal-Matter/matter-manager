require "json"

module App
  # Fans status changes out to the browsers and MCP clients watching them
  class StatusHub
    alias Listener = Proc(String, Nil)

    @listeners = {} of UInt64 => Listener
    @next_id = 0_u64
    @lock = Mutex.new

    def subscribe(&listener : String ->) : UInt64
      @lock.synchronize do
        @next_id += 1
        @listeners[@next_id] = listener
        @next_id
      end
    end

    def unsubscribe(id : UInt64) : Nil
      @lock.synchronize { @listeners.delete(id) }
    end

    def listeners : Int32
      @lock.synchronize { @listeners.size }
    end

    # Sends an event, `{"type": type, ...}`, to every listener
    def publish(type : String, payload) : Nil
      message = {type: type, data: payload}.to_json
      listeners = @lock.synchronize { @listeners.values }
      listeners.each do |listener|
        listener.call(message)
      rescue error
        Log.debug(exception: error) { "status listener failed" }
      end
    end
  end
end
