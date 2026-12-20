require "socket"

module App
  # The reverse proxies whose `X-Forwarded-*` headers are believed. Anyone can
  # send those headers, so from any other address they're ignored: otherwise a
  # client picks the address its sign in attempts are counted against.
  module TrustedProxies
    # An address or a CIDR range, IPv4 addresses are 4 bytes and IPv6 16
    record Network, bytes : Bytes, prefix : Int32 do
      def includes?(address : Bytes) : Bool
        return false unless address.size == bytes.size
        whole, bits = prefix.divmod(8)
        return false unless address[0, whole] == bytes[0, whole]
        return true if bits.zero?
        mask = (0xff_u8 << (8 - bits)) & 0xff_u8
        (address[whole] & mask) == (bytes[whole] & mask)
      end
    end

    class_property networks : Array(Network) = parse(TRUSTED_PROXIES)

    # "127.0.0.1, ::1, 172.16.0.0/12", as TRUSTED_PROXIES gives them
    def self.parse(text : String) : Array(Network)
      text.split(',').map(&.strip).reject(&.empty?).map do |entry|
        address, separator, length = entry.partition('/')
        bytes = self.bytes(address) || raise ArgumentError.new("TRUSTED_PROXIES entry #{entry} isn't an IP address or CIDR range")
        prefix = separator.empty? ? bytes.size * 8 : length.to_i?
        unless prefix && 0 <= prefix <= bytes.size * 8
          raise ArgumentError.new("TRUSTED_PROXIES entry #{entry} has an invalid prefix length")
        end
        Network.new(bytes, prefix)
      end
    end

    # An address as bytes, nil when it isn't one. IPv4 addresses that arrive
    # mapped into IPv6 (`::ffff:a.b.c.d`) are IPv4.
    def self.bytes(address : String) : Bytes?
      address = address.strip.lchop('[').split(']').first.split('%').first
      if address.size > 7 && address[0, 7].downcase == "::ffff:" && address.count('.') == 3
        address = address[7..]
      end
      if fields = Socket::IPAddress.parse_v4_fields?(address)
        return fields.to_slice.dup
      end
      fields = Socket::IPAddress.parse_v6_fields?(address) || return
      bytes = Bytes.new(16)
      fields.each_with_index do |word, index|
        bytes[index * 2] = (word >> 8).to_u8
        bytes[index * 2 + 1] = (word & 0xff).to_u8
      end
      mapped = bytes[0, 10].all?(&.zero?) && bytes[10] == 0xff && bytes[11] == 0xff
      mapped ? bytes[12, 4].dup : bytes
    end

    def self.trusted?(address : String) : Bool
      bytes = self.bytes(address) || return false
      networks.any?(&.includes?(bytes))
    end

    # The client's address: the connection's, unless that's a trusted proxy. Then
    # it's the last address in X-Forwarded-For that isn't a trusted proxy itself,
    # earlier entries are whatever the client sent.
    def self.client_address(peer : String, forwarded_for : String?, real_ip : String? = nil) : String
      return peer unless trusted?(peer)
      if forwarded_for
        entries = forwarded_for.split(',').map(&.strip).select { |entry| bytes(entry) }
        return entries.reverse.find { |entry| !trusted?(entry) } || entries.first? || peer
      end
      real_ip.try(&.strip.presence).try { |address| bytes(address) ? address : nil } || peer
    end
  end
end
