# The web app and the service description
@[AC::MCP(hide: true)]
class App::Root < App::Base
  base "/"

  # the single page app
  @[AC::Route::GET("/", content_type: "text/html")]
  def index : String
    path = File.join(STATIC_FILE_PATH, "index.html")
    File.exists?(path) ? File.read(path) : "<!DOCTYPE html><title>#{NAME}</title><p>The web app hasn't been built, run <code>npm run build</code> in frontend/.</p>"
  end

  struct Health
    include JSON::Serializable
    getter name : String = NAME
    getter version : String = VERSION
    getter? docker : Bool

    def initialize(@docker)
    end
  end

  # used by the container health check
  @[AC::Route::GET("/api/health")]
  def health : Health
    Health.new(Docker.new.available?)
  end

  # this file is built as part of the docker build
  OPENAPI = YAML.parse(File.exists?("openapi.yml") ? File.read("openapi.yml") : "{}")

  # returns the OpenAPI representation of this service
  @[AC::Route::GET("/openapi")]
  def openapi : YAML::Any
    OPENAPI
  end
end
