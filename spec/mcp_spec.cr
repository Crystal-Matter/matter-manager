require "./spec_helper"

describe "MCP server" do
  router = AC::SpecHelper.new
  ActionController::MCPServer.mount(router, App::MCP_PATH)
  client = router.hot_topic

  _admin, admin_token = SpecSupport.user("mcp-admin", App::User::Role::Admin)
  _viewer, viewer_token = SpecSupport.user("mcp-viewer", App::User::Role::Viewer)

  # sends a JSON-RPC request as the token's owner, returning the result
  rpc = ->(token : String, method : String, params : Hash(String, JSON::Any)) do
    body = {jsonrpc: "2.0", id: 1, method: method, params: params}.to_json
    response = client.post(App::MCP_PATH, headers: SpecSupport.headers(token), body: body)
    response.status_code.should eq 200
    JSON.parse(response.body)["result"]
  end
  call = ->(token : String, name : String, arguments : String) do
    rpc.call(token, "tools/call", {"name" => JSON::Any.new(name), "arguments" => JSON.parse(arguments)})
  end

  it "explains how to build bridges" do
    result = rpc.call(admin_token, "initialize", {"protocolVersion" => JSON::Any.new("2025-11-25")})
    result["serverInfo"]["name"].should eq App::NAME
    result["instructions"].as_s.should contain "guide://bridge-development"
  end

  it "lists the tools with cards and hides account management" do
    tools = rpc.call(admin_token, "tools/list", {} of String => JSON::Any)["tools"].as_a
    names = tools.map(&.["name"].as_s)
    names.should contain "bridges_index"
    names.should contain "devices_index"

    opened = call.call(admin_token, "open_toolbox", %({"name": "bridges"}))
    toolbox = opened["structuredContent"]["tools"].as_a.map(&.["name"].as_s)
    toolbox.should contain "bridges_create"
    toolbox.should contain "bridges_update_config"
    names.should contain "bridges_open_pairing_window"

    (names + toolbox).none?(&.starts_with?("tokens_")).should be_true
    (names + toolbox).none?(&.starts_with?("auth_")).should be_true
  end

  it "serves the bridge development guide as a resource" do
    result = rpc.call(admin_token, "resources/read", {"uri" => JSON::Any.new("guide://bridge-development")})
    result["contents"][0]["text"].as_s.should contain "Matter manual pairing code"
  end

  it "applies roles to tool calls" do
    result = call.call(viewer_token, "bridges_create", %({"body": {"repository": "Crystal-Matter/tuya-matter"}}))
    result["structuredContent"]["status"].should eq 403

    result = call.call(viewer_token, "bridges_index", "{}")
    result["structuredContent"]["status"].should eq 200
  end
end
