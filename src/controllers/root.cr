# The web app and the service description
@[AC::MCP(hide: true)]
class App::Root < App::Base
  base "/"

  # the single page app
  @[AC::Route::GET("/")]
  def index : Nil
    path = File.join(STATIC_FILE_PATH, "index.html")
    page = File.exists?(path) ? File.read(path) : "<!DOCTYPE html><title>#{NAME}</title><p>The web app hasn't been built, run <code>npm run build</code> in frontend/.</p>"
    render html: page
  end

  struct Health
    include JSON::Serializable
    getter name : String = NAME
    getter version : String = VERSION
    getter? docker : Bool
    # changes each time the manager starts, so clients can tell it restarted
    getter started_at : Int64 = STARTED_AT.to_unix

    def initialize(@docker)
    end
  end

  STARTED_AT = Time.utc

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
