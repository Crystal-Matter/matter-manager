require "crypto/subtle"

# libxcrypt, which reads every hash current Linux distributions write: yescrypt
# ($y$, the default on Debian, Ubuntu and Raspberry Pi OS), SHA-512 ($6$) and older.
# crypt_rn is libxcrypt's own, so linking fails rather than fall back to musl's
# crypt, which can't read yescrypt.
@[Link("crypt")]
lib LibCrypt
  fun crypt_rn(phrase : LibC::Char*, setting : LibC::Char*, data : Void*, size : LibC::Int) : LibC::Char*
end

module App
  # Signing in with the user accounts on the server itself. The manager reads the
  # host's passwd, shadow and group files, mounted read only, and checks passwords
  # against their hashes. It never changes them.
  module LocalAccounts
    Log = App::Log.for("local-accounts")

    # struct crypt_data in libxcrypt, the largest of the crypt_r implementations
    CRYPT_DATA_SIZE = 32768

    # accounts people sign in with: not root, system accounts or nobody (65534)
    FIRST_UID =  1000
    LAST_UID  = 65533

    # Linux user names are at most 32 characters, and nobody types a 1 KB password
    MAXIMUM_USERNAME =   64
    MAXIMUM_PASSWORD = 1024

    record Account, name : String, uid : Int32, gid : Int32, full_name : String, shell : String

    # where the host's passwd, shadow and group files are
    class_property directory : String = LOCAL_ACCOUNTS_PATH
    # only members of this group can sign in, when set
    class_property group : String? = LOCAL_SIGN_IN_GROUP

    # Why local accounts can't be used, nil when they can
    def self.problem : String?
      passwd = File.join(directory, "passwd")
      shadow = File.join(directory, "shadow")
      return "#{passwd} isn't there, mount the host's /etc" unless File.exists?(passwd)
      return "#{shadow} isn't there, mount the host's /etc" unless File.exists?(shadow)
      File.open(shadow, &.read_byte)
      nil
    rescue File::AccessDeniedError
      "the manager can't read #{shadow}, add the host's shadow group to the container (SHADOW_GID)"
    rescue error : IO::Error
      "#{error.message}"
    end

    def self.available? : Bool
      problem.nil?
    end

    # The account a username and password sign in as, nil when they don't match
    # an account that can sign in
    def self.authenticate(username : String, password : String) : Account?
      username = username.strip
      return if username.empty? || password.empty? || password.includes?('\0') || username.includes?(':')
      return if username.size > MAXIMUM_USERNAME || password.bytesize > MAXIMUM_PASSWORD
      account = find(username)
      hash = account && allowed?(account) ? shadow_hash(account.name) : nil
      unless account && hash
        # the same work for unknown accounts, so timing doesn't reveal which exist
        verify(password, DUMMY_HASH)
        return
      end
      verify(password, hash) ? account : nil
    end

    # a yescrypt hash of nothing anyone types, for unknown accounts
    private DUMMY_HASH = "$y$j9T$xtU5hhGAWYCr/qK6V5Peo1$7jig/bDwm.FI29Bi8JHT4lpu/g26XZE6oFj4eMUxjf5"

    def self.find(username : String) : Account?
      each_line("passwd") do |fields|
        next unless fields[0]? == username && fields.size >= 7
        uid = fields[2].to_i? || return
        gid = fields[3].to_i? || return
        full_name = fields[4].split(',').first.strip
        return Account.new(fields[0], uid, gid, full_name.presence || fields[0], fields[6])
      end
      nil
    end

    # people's accounts, with a login shell, in the sign in group when there is one
    def self.allowed?(account : Account) : Bool
      return false unless FIRST_UID <= account.uid <= LAST_UID
      return false if account.shell.ends_with?("nologin") || account.shell.ends_with?("/false") || account.shell.empty?
      if required = group
        return member?(account, required)
      end
      true
    end

    def self.member?(account : Account, group_name : String) : Bool
      each_line("group") do |fields|
        next unless fields[0]? == group_name
        return true if fields[2]?.try(&.to_i?) == account.gid
        return (fields[3]? || "").split(',').map(&.strip).includes?(account.name)
      end
      false
    end

    # the account's password hash, nil when it's locked or has no password
    def self.shadow_hash(username : String) : String?
      each_line("shadow") do |fields|
        next unless fields[0]? == username
        hash = fields[1]? || return
        return if hash.empty? || hash.starts_with?('!') || hash.starts_with?('*')
        return hash
      end
      nil
    end

    def self.verify(password : String, hash : String) : Bool
      data = Bytes.new(CRYPT_DATA_SIZE)
      result = LibCrypt.crypt_rn(password, hash, data, data.size)
      return false if result.null?
      computed = String.new(result)
      # libxcrypt answers "*0" or "*1" for hashes it can't read
      return false if computed.starts_with?('*')
      Crypto::Subtle.constant_time_compare(computed, hash)
    ensure
      data.try &.fill(0_u8)
    end

    private def self.each_line(file : String, &)
      File.each_line(File.join(directory, file)) do |line|
        next if line.blank? || line.starts_with?('#')
        yield line.split(':')
      end
    rescue error : File::Error
      Log.warn { "can't read #{file}: #{error.message}" }
    end

    # Slows down guessing: after FAILURES failed attempts from an address, or for
    # a username, within WINDOW, attempts are refused until the window passes
    module Throttle
      FAILURES = 5
      WINDOW   = 15.minutes

      # the most addresses and usernames counted at once. Past it, new ones wait,
      # so guessing with made up usernames can't use up the server's memory
      MAXIMUM_KEYS = 20_000

      @@failures = {} of String => Array(Time)
      @@lock = Mutex.new

      # Counts an attempt against `keys` before the password is checked, so
      # attempts made at the same time can't all get through. Returns how long
      # until they may try again, nil when this attempt may go ahead. A sign in
      # that works clears them with `succeeded`.
      def self.attempt(keys : Array(String)) : Time::Span?
        now = Time.utc
        @@lock.synchronize do
          waits = keys.compact_map do |key|
            recent = (@@failures[key]? || [] of Time).select { |time| now - time < WINDOW }
            recent.empty? ? @@failures.delete(key) : (@@failures[key] = recent)
            WINDOW - (now - recent.first) if recent.size >= FAILURES
          end
          next waits.max if waits.max?
          if @@failures.size + keys.size > MAXIMUM_KEYS
            @@failures.reject! { |_key, times| times.all? { |time| now - time >= WINDOW } }
            next WINDOW if @@failures.size + keys.size > MAXIMUM_KEYS && keys.any? { |key| !@@failures.has_key?(key) }
          end
          keys.each { |key| (@@failures[key] ||= [] of Time) << now }
          nil
        end
      end

      # how long until `keys` may try again, nil when they may now
      def self.wait(keys : Array(String)) : Time::Span?
        now = Time.utc
        @@lock.synchronize do
          keys.compact_map do |key|
            recent = (@@failures[key]? || [] of Time).select { |time| now - time < WINDOW }
            @@failures[key] = recent
            WINDOW - (now - recent.first) if recent.size >= FAILURES
          end.max?
        end
      end

      def self.failed(keys : Array(String)) : Nil
        @@lock.synchronize { keys.each { |key| (@@failures[key] ||= [] of Time) << Time.utc } }
      end

      def self.succeeded(keys : Array(String)) : Nil
        @@lock.synchronize { keys.each { |key| @@failures.delete(key) } }
      end

      def self.reset : Nil
        @@lock.synchronize { @@failures.clear }
      end
    end
  end
end
