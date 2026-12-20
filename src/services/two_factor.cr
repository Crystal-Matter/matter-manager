require "crystal-two-factor-auth"
require "crypto/subtle"
require "digest/sha256"
require "random/secure"
require "uri"

module App
  # Optional two-factor sign in: a time based code (TOTP) from an authenticator
  # app such as Google Authenticator, 1Password or Authy, asked for after the
  # password or sign in provider. Each person turns it on for themselves.
  #
  # API tokens aren't asked for a code, they're made after signing in.
  module TwoFactor
    Log = App::Log.for("two-factor")

    ISSUER = NAME
    STEP   = TOTP::DEFAULT_TIME_STEP_SECONDS
    # base32 characters, 160 bits as RFC 4226 recommends
    SECRET_LENGTH = 32
    # one-time codes for when the phone is lost
    RECOVERY_CODES = 8

    struct Status
      include JSON::Serializable

      getter? enabled : Bool
      # recovery codes that haven't been used
      getter recovery_codes : Int32

      def initialize(@enabled, @recovery_codes)
      end
    end

    # What an authenticator app needs: scan the QR code or type the secret
    struct Setup
      include JSON::Serializable

      getter secret : String
      getter uri : String
      getter qr_svg : String

      def initialize(@secret, @uri, @qr_svg)
      end
    end

    private record Row, secret : String, enabled : Bool, last_step : Int64, recovery : Array(String)

    private def self.row?(user_id : Int64) : Row?
      Database.db.query_one?("SELECT secret, enabled, last_step, recovery FROM two_factor WHERE user_id = ?", user_id) do |row|
        Row.new(row.read(String), row.read(Int64) != 0, row.read(Int64), Array(String).from_json(row.read(String)))
      end
    end

    def self.enabled?(user_id : Int64) : Bool
      row?(user_id).try(&.enabled) || false
    end

    def self.status(user_id : Int64) : Status
      row = row?(user_id)
      enabled = row.try(&.enabled) || false
      Status.new(enabled, enabled && row ? row.recovery.size : 0)
    end

    # Makes a new secret for the person to add to their authenticator app. Nothing
    # is asked for at sign in until `enable` has seen a code from it.
    def self.setup(user : User) : Setup
      raise BridgeManager::Conflict.new("two-factor sign in is already on, turn it off first") if enabled?(user.id)
      secret = TOTP.generate_base32_secret(SECRET_LENGTH)
      Database.db.exec(<<-SQL, user.id, secret, Time.utc.to_unix)
        INSERT INTO two_factor (user_id, secret, enabled, last_step, recovery, created_at) VALUES (?, ?, 0, 0, '[]', ?)
        ON CONFLICT (user_id) DO UPDATE SET secret = excluded.secret, last_step = 0, recovery = '[]', created_at = excluded.created_at
        SQL
      uri = self.uri(user.email.presence || user.uid, secret)
      Setup.new(secret, uri, Bridge.qr_svg(uri, "Two-factor sign in QR code"))
    end

    # The otpauth:// address authenticator apps read from the QR code
    def self.uri(account : String, secret : String) : String
      label = URI.encode_path_segment("#{ISSUER}:#{account}")
      "otpauth://totp/#{label}?secret=#{secret}&issuer=#{URI.encode_www_form(ISSUER)}"
    end

    # Turns two-factor sign in on once a code shows the authenticator app has the
    # secret. Returns the recovery codes, shown once, or nil when the code is wrong.
    def self.enable(user_id : Int64, code : String) : Array(String)?
      row = row?(user_id) || raise BridgeManager::Conflict.new("set two-factor sign in up first")
      raise BridgeManager::Conflict.new("two-factor sign in is already on") if row.enabled
      step = totp_step(row.secret, normalise(code)) || return
      codes = Array.new(RECOVERY_CODES) { Random::Secure.hex(5) }
      Database.db.exec("UPDATE two_factor SET enabled = 1, last_step = ?, recovery = ? WHERE user_id = ?",
        step, codes.map { |recovery| digest(recovery) }.to_json, user_id)
      Log.info { "user #{user_id} turned two-factor sign in on" }
      codes.map { |recovery| "#{recovery[0, 5]}-#{recovery[5, 5]}" }
    end

    # Whether `code` is the person's current authenticator code, or one of their
    # unused recovery codes. Each works once.
    def self.verify(user_id : Int64, code : String) : Bool
      row = row?(user_id) || return false
      return false unless row.enabled
      code = normalise(code)
      if code.matches?(/\A\d{6}\z/)
        step = totp_step(row.secret, code) || return false
        # a code that was already used is refused, whoever overheard it can't use it again
        updated = Database.db.exec("UPDATE two_factor SET last_step = ? WHERE user_id = ? AND last_step < ?", step, user_id, step)
        !updated.rows_affected.zero?
      else
        hashed = digest(code)
        index = row.recovery.index { |stored| Crypto::Subtle.constant_time_compare(stored, hashed) } || return false
        remaining = row.recovery.dup.tap(&.delete_at(index))
        Database.db.exec("UPDATE two_factor SET recovery = ? WHERE user_id = ?", remaining.to_json, user_id)
        Log.warn { "user #{user_id} signed in with a recovery code, #{remaining.size} left" }
        true
      end
    end

    # Turns two-factor sign in off, true when it was on or being set up
    def self.disable(user_id : Int64) : Bool
      removed = !Database.db.exec("DELETE FROM two_factor WHERE user_id = ?", user_id).rows_affected.zero?
      Log.info { "two-factor sign in was turned off for user #{user_id}" } if removed
      removed
    end

    # The time step `code` is right for: now, or the step either side of it for
    # clocks that are a little out. nil when it's wrong.
    def self.totp_step(secret : String, code : String, now : Time = Time.utc) : Int64?
      return unless code.matches?(/\A\d{6}\z/)
      current = now.to_unix // STEP
      {0_i64, -1_i64, 1_i64}.each do |offset|
        step = current + offset
        expected = TOTP.generate_number_string(secret, step * STEP * 1000)
        return step if Crypto::Subtle.constant_time_compare(expected, code)
      end
      nil
    end

    # codes as people type them: "123 456", "ab12c-d34ef"
    private def self.normalise(code : String) : String
      code.delete { |char| char.whitespace? || char == '-' }.downcase
    end

    private def self.digest(code : String) : String
      Digest::SHA256.hexdigest(code)
    end
  end
end
