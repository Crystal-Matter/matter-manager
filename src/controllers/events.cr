# Live updates for the UI over WebSockets
class App::Events < App::Base
  base "/api"

  getter bridges : BridgeManager { BridgeManager.instance }

  @[AC::Route::Filter(:before_action)]
  def authenticate
    require_access!
  end

  # bridge status changes: `{"type": "bridge", "data": status}` and
  # `{"type": "removed", "data": {"id": id}}`
  @[AC::Route::WebSocket("/events")]
  def events(socket) : Nil
    send = ->(message : String) do
      socket.send(message) unless socket.closed?
      nil
    end
    id = bridges.hub.subscribe(&send)
    # the current state, so the page doesn't need to load it first
    bridges.all.each { |bridge| send.call({type: "bridge", data: bridge.status}.to_json) }
    socket.on_close { bridges.hub.unsubscribe(id) }
  end

  # a bridge's output as it happens, one JSON log line per message
  @[AC::Route::WebSocket("/bridges/:id/logs/stream")]
  def logs(socket, id : String, tail : Int32 = 200) : Nil
    bridge = bridges.find(id)
    container = bridge.container || bridge.tap(&.refresh_container).container
    unless container
      socket.close(HTTP::WebSocket::CloseCode::NormalClosure, "the bridge has no container")
      return
    end
    cancel = Channel(Nil).new
    socket.on_close { cancel.close }
    spawn(name: "#{id} logs") do
      bridges.docker.stream_logs(container.id, tail: tail.clamp(0, 5000), follow: true, tty: container.tty?, cancel: cancel) do |line|
        raise IO::Error.new("closed") if socket.closed?
        socket.send(line.to_json)
      end
    rescue IO::Error
    rescue error
      Log.debug { "#{id} log stream ended: #{error.message}" }
    ensure
      socket.close unless socket.closed?
    end
  end
end
