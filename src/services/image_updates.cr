module App
  # Whether a bridge has an update: a newer image in its registry, a newer image
  # already downloaded but not running yet, or new commits in its repository
  struct UpdateStatus
    include JSON::Serializable

    getter? available : Bool
    # why an update is available, for people to read
    getter reasons : Array(String)
    # the registry digest of the image on the host, and the newest one in the registry
    getter current_digest : String?
    getter latest_digest : String?
    # why the last check couldn't finish, a registry that couldn't be reached say
    getter error : String?
    @[JSON::Field(converter: Time::EpochConverter)]
    getter checked_at : Time?

    def initialize(@reasons = [] of String, @current_digest = nil, @latest_digest = nil, @error = nil, @checked_at = nil)
      @available = !@reasons.empty?
    end

    # Decides what's out of date from what the check found
    #
    # - `local`: the image on the host, nil when it isn't downloaded
    # - `latest`: the registry's digest, nil when the registry couldn't be reached
    # - `running_image_id`: the image ID of the running container, if it runs
    # - `head`, `remote_head`: the checked out and the remote commit, nil when unknown
    def self.decide(repository : String, local : Docker::Image?, latest : String?, running_image_id : String?,
                    head : String?, remote_head : String?, error : String? = nil) : UpdateStatus
      reasons = [] of String
      current = local.try(&.digests_for(repository).first?)
      if latest && local && !local.digests_for(repository).includes?(latest)
        reasons << "A newer image is available"
      elsif latest && local.nil? && running_image_id
        # the image was removed from under the container, an update pulls it again
        reasons << "A newer image is available"
      end
      if local && running_image_id && running_image_id != local.id
        reasons << "A downloaded image isn't running yet"
      end
      if head && remote_head && head != remote_head
        reasons << "The repository has new commits"
      end
      new(reasons, current, latest, error, Time.utc)
    end
  end

  # How far an update has got, shown while it runs
  struct UpdateProgress
    include JSON::Serializable

    # what the update is doing: fetching the repository, downloading the image, ...
    getter step : String
    # 0 to 100 while downloading, when the image's size is known
    getter percent : Int32?
    # bytes downloaded and in total, or the registry's status line
    getter detail : String?

    def initialize(@step, @percent = nil, @detail = nil)
    end
  end
end
