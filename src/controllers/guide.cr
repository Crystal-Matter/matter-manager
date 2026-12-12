# Guides for building Matter bridges the manager can install
class App::Guide < App::Authenticated
  base "/api/guide"

  GUIDES = {
    "bridge-development" => "bridge-development.md",
    "manifest"           => "manifest.md",
  }

  # how to build a Matter bridge the manager can install: project layout, the
  # matter-bridge.yml manifest, configuration schema, Matter device patterns,
  # Docker image, CI and how to test and install it with this server
  @[AC::MCP(resource: "guide://{name}", mime_type: "text/markdown", root: true)]
  @[AC::Route::GET("/:name")]
  def show(
    @[AC::Param::Info(description: "the guide: bridge-development or manifest", example: "bridge-development")]
    name : String,
  ) : Nil
    file = GUIDES[name]? || raise BridgeManager::NotFound.new("there's no #{name} guide, try #{GUIDES.keys.join(" or ")}")
    response.content_type = "text/markdown; charset=utf-8"
    render text: App::Guide.read(file)
  end

  def self.read(file : String) : String
    File.read(File.join(DOCS_PATH, file))
  end

  # build a new Matter bridge for a kind of device and install it with this manager
  @[AC::MCP(prompt: true, root: true)]
  def build_bridge(
    @[AC::Param::Info(description: "the devices the bridge exposes and how they're controlled locally", example: "Daikin air conditioners over their local HTTP API")]
    devices : String,
  ) : String
    <<-PROMPT
      Build a Matter bridge for #{devices}, then install and test it with the matter-manager MCP server.

      1. Read the guide://bridge-development and guide://manifest resources first, and follow them exactly.
      2. Develop and test the bridge on your own machine, never on the server the manager runs on.
      3. Publish a multi-architecture (amd64 and arm64) image and push the repository.
      4. Install it with the bridges toolbox, write its configuration, start it and check its logs.
      5. Check the bridge's status and devices, then try each control and confirm the device changed.
      PROMPT
  end
end
