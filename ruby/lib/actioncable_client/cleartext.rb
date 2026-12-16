# frozen_string_literal: true

require "uri"

module ActionCableClient
  # Keeps credentials off cleartext connections, and tokens out of what the
  # client says about its URL. :nodoc:
  module Cleartext
    # The request headers that carry who the caller is. The client refuses to
    # send any of them over a cleartext connection to a host that isn't
    # loopback or a development host.
    CREDENTIAL_HEADERS = %w[Cookie Authorization].freeze

    module_function

    # Whether a dial to url carrying headers may go ahead: it carries no
    # credential, or it is wss:// or https://, or names a host
    # permits_host? allows. A URL that doesn't parse is refused when it would
    # carry a credential, since nothing shows it is safe and a custom
    # transport may read it more loosely than URI does.
    def permits?(url, headers, development_hosts)
      !carries_credentials?(headers) || permits_credentials?(url, development_hosts)
    end

    # Whether headers sets a credential header to anything but empty. Names are
    # compared without regard to case, since a header hash built by hand needn't
    # be canonical.
    def carries_credentials?(headers)
      headers.any? do |name, value|
        CREDENTIAL_HEADERS.any? { |credential| name.to_s.casecmp?(credential) } && !value.to_s.empty?
      end
    end

    def permits_credentials?(url, development_hosts)
      endpoint = URI.parse(url)

      case endpoint.scheme.to_s.downcase(:ascii)
      when "wss", "https" then true
      when "ws", "http" then permits_host?(endpoint.hostname, development_hosts)
      else false
      end
    rescue URI::Error
      false
    end

    # Whether host, a URL's hostname with port and brackets stripped, may be
    # reached over a cleartext scheme: it is loopback, or a development host
    # the caller listed.
    def permits_host?(host, development_hosts)
      host = host.to_s.downcase(:ascii)

      loopback?(host) || (!host.empty? && development_hosts.include?(host))
    end

    # Whether an ASCII-lowercased host is localhost, a name under .localhost
    # (RFC 6761), or a loopback literal. The comparison is exact: a trailing
    # dot, a suffix, or a lookalike is some other host. A name holds no colon
    # and no percent sign: with one, the host is an IPv6 literal whose zone
    # ends in .localhost, or an escape another parser may decode.
    def loopback?(host)
      host == "localhost" || host == "127.0.0.1" || host == "::1" ||
        (host.end_with?(".localhost") && !host.match?(/[:%]/))
    end

    # Lowercases hosts in ASCII alone. String#downcase folds U+212A KELVIN SIGN
    # to k, which would let a lookalike host match a listed one.
    def development_hosts(hosts)
      Array(hosts).map { |host| host.to_s.downcase(:ascii) }.uniq.freeze
    end

    # How a URL appears in an error or a log line: its scheme, host, and path.
    # Userinfo, the query, and the fragment are dropped, since an Action Cable
    # URL often carries a token in its query. A URL that doesn't parse is
    # named by that fact alone.
    def redact(url)
      scheme, _, host, port, _, path, = URI.split(url.to_s)

      if scheme.nil? || host.to_s.empty?
        "(unparseable URL)"
      else
        "#{scheme}://#{host}#{":#{port}" if port}#{path}"
      end
    rescue URI::Error
      "(unparseable URL)"
    end
  end
end
