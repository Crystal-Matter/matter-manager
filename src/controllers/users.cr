# People who can use the manager. Admins make changes, viewers can only look.
class App::Users < App::Authenticated
  base "/api/users"

  # the signed in user
  @[AC::Route::GET("/current")]
  def current : User
    current_user!
  end

  # everyone who has signed in
  @[AC::MCP(hide: true)]
  @[AC::Route::GET("/")]
  def index : Array(User)
    require_admin!
    User.all
  end

  struct RoleChange
    include JSON::Serializable
    getter role : User::Role

    def initialize(@role)
    end
  end

  # changes a person's role, admin or viewer
  @[AC::MCP(hide: true)]
  @[AC::Route::PATCH("/:id", body: :change)]
  def update(id : Int64, change : RoleChange) : User
    require_admin!
    user = User.find?(id) || raise BridgeManager::NotFound.new("there's no user #{id}")
    if user.admin? && change.role.viewer? && User.admin_count <= 1
      raise BridgeManager::Conflict.new("the manager needs at least one admin")
    end
    User.update_role(id, change.role) || user
  end

  # removes a person, they can sign in again as a viewer
  @[AC::MCP(hide: true)]
  @[AC::Route::DELETE("/:id", status_code: HTTP::Status::NO_CONTENT)]
  def destroy(id : Int64) : Nil
    admin = require_admin!
    raise BridgeManager::Conflict.new("you can't remove yourself") if admin.id == id
    User.delete(id)
  end
end
