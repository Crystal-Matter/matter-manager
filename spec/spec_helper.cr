require "spec"
require "file_utils"

# the manager keeps its state under MANAGER_HOME, specs use a throwaway one
SPEC_HOME = File.join(Dir.tempdir, "matter-manager-spec-#{Process.pid}")
ENV["MANAGER_HOME"] = SPEC_HOME
ENV["DOCKER_SOCKET"] = File.join(SPEC_HOME, "docker.sock")
ENV["DEVELOPER_SIGN_IN"] = "true"
Dir.mkdir_p(SPEC_HOME)

# Helper methods for testing controllers (curl, with_server, context)
require "action-controller/spec_helper"

require "../src/config"

App::Database.connect(File.join(SPEC_HOME, "spec.db"))
# the manager runs as it does in production, with no Docker behind its socket
App::BridgeManager.start

Spec.after_suite do
  App::Database.close
  FileUtils.rm_rf(SPEC_HOME)
end

module SpecSupport
  extend self

  # a user and a bearer token for them, a viewer unless a role is given
  def user(name : String, role : App::User::Role? = App::User::Role::Viewer) : {App::User, String}
    user = App::User.sign_in("spec", name, name, nil, nil)
    user = App::User.update_role(user.id, role) || user if role
    _token, secret = App::ApiToken.create(user.id, "spec")
    {user, secret}
  end

  def headers(secret : String? = nil) : HTTP::Headers
    headers = HTTP::Headers{"Content-Type" => "application/json", "Accept" => "application/json"}
    headers["Authorization"] = "Bearer #{secret}" if secret
    headers
  end

  # a temporary directory holding the files given
  def repository(files : Hash(String, String), &)
    directory = File.join(SPEC_HOME, "repo-#{Random::Secure.hex(4)}")
    files.each do |name, content|
      path = File.join(directory, name)
      Dir.mkdir_p(File.dirname(path))
      File.write(path, content)
    end
    yield directory
  ensure
    FileUtils.rm_rf(directory) if directory
  end
end

# the first person to sign in, the admin
FIRST_ADMIN = SpecSupport.user("first", nil)
