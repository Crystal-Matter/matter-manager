# People who can use the manager. Admins make changes, viewers can only look, and
# people who are pending wait for an admin to let them in.
class App::Users < App::Base
  base "/api/users"

  # the signed in user, the only thing a pending person can read
  @[AC::Route::GET("/current")]
  def current : User
    current_user!
  end

  # answers once an admin has let the signed in user in, MCP clients are checked with it
  @[AC::MCP(hide: true)]
  @[AC::Route::GET("/access", status_code: HTTP::Status::NO_CONTENT)]
  def access : Nil
    require_access!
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

  # changes a person's role: admin, viewer or pending, which lets them see nothing
  @[AC::MCP(hide: true)]
  @[AC::Route::PATCH("/:id", body: :change)]
  def update(id : Int64, change : RoleChange) : User
    require_admin!
    user = User.find?(id) || raise BridgeManager::NotFound.new("there's no user #{id}")
    if user.admin? && !change.role.admin? && User.admin_count <= 1
      raise BridgeManager::Conflict.new("the manager needs at least one admin")
    end
    User.update_role(id, change.role) || user
  end

  # turns a person's two-factor sign in off, for when they've lost their phone and
  # their recovery codes. They sign in without a code until they set it up again
  @[AC::MCP(hide: true)]
  @[AC::Route::DELETE("/:id/two_factor", status_code: HTTP::Status::NO_CONTENT)]
  def reset_two_factor(id : Int64) : Nil
    admin = require_admin!
    raise BridgeManager::Conflict.new("turn your own off under Two-factor sign in, with a code") if admin.id == id
    User.find?(id) || raise BridgeManager::NotFound.new("there's no user #{id}")
    TwoFactor.disable(id)
  end

  # removes a person. They can sign in again, and wait for an admin to let them in
  @[AC::MCP(hide: true)]
  @[AC::Route::DELETE("/:id", status_code: HTTP::Status::NO_CONTENT)]
  def destroy(id : Int64) : Nil
    admin = require_admin!
    raise BridgeManager::Conflict.new("you can't remove yourself") if admin.id == id
    User.delete(id)
  end
end
