# frozen_string_literal: true

require "test_helper"

class CleartextTest < CableTest
  Cleartext = ActionCableClient::Cleartext
  CleartextCredentialsError = ActionCableClient::CleartextCredentialsError

  def test_client_refuses_credentials_over_cleartext
    [
      "ws://cable.example.com/cable",
      "http://cable.example.com/cable",
      "WS://cable.example.com/cable",
      "ws://localhost.evil.com/cable",
      "ws://localhost@evil.com/cable",
      "ws://evil.com\\@localhost/cable",
      "ws://localhost\\@evil.com/cable",
      "ws://127.0.0.1.evil.com/cable",
      "ws://localhost./cable",
      "ws://[::1].evil.com/cable",
      "ws://[2001:db8::1%25eth0.localhost]:3000/cable",
      "ws://evil.com%2F.localhost/cable",
      "ws://localhost.evil.com:3000/cable?host=localhost",
      "ws://localhost:bad port/cable"
    ].each do |url|
      assert_refused url, cookie: "session=secret"
    end
  end

  def test_client_sends_credentials_over_cleartext_to_loopback
    [
      "ws://localhost/cable",
      "ws://localhost:3000/cable",
      "ws://LOCALHOST:3000/cable",
      "http://localhost:3000/cable",
      "ws://127.0.0.1:3000/cable",
      "ws://[::1]:3000/cable",
      "ws://app.localhost/cable",
      "ws://user@localhost/cable",
      "wss://cable.example.com/cable",
      "https://cable.example.com/cable"
    ].each do |url|
      transport = assert_dialed(url, cookie: "session=secret")
      assert_equal "session=secret", transport.dialed_with[:headers]["Cookie"], url
    end
  end

  def test_client_dials_cleartext_without_credentials
    assert_dialed "ws://cable.example.com/cable", header: { "Cookie" => "", "X-Trace" => "1" }
  end

  def test_client_refuses_every_credential_header_over_cleartext
    {
      "Cookie" => { cookie: "session=secret" },
      "Authorization" => { header: { "Authorization" => "Bearer secret" } },
      "lowercase cookie" => { header: { "cookie" => "session=secret" } },
      "lowercase authorization" => { header: { "authorization" => "Bearer secret" } },
      "a symbol name" => { header: { authorization: "Bearer secret" } },
      "from a header provider" => { header_provider: -> { { "Authorization" => "Bearer secret" } } }
    }.each do |name, options|
      assert_refused "ws://cable.example.com/cable", name, **options
    end
  end

  def test_client_sends_credentials_over_cleartext_to_a_development_host
    {
      "ws://cable.myapp.test/cable" => true,
      "ws://CABLE.MyApp.Test:3000/cable" => true,
      "http://cable.myapp.test/cable" => true,
      "ws://x.cable.myapp.test/cable" => false,
      "ws://cable.myapp.test.evil.com/cable" => false,
      "ws://cable.myapp.test@evil.test/cable" => false,
      "ws://cable.myapp.test./cable" => false,
      "ws://other.test/cable" => false,
      # U+212A KELVIN SIGN lowercases to k outside ASCII.
      "ws://Kamal.test/cable" => false,
      "ws://%E2%84%AAamal.test/cable" => false
    }.each do |url, allowed|
      options = { cookie: "session=secret", development_hosts: [ "cable.myapp.test", "kamal.test" ] }

      if allowed
        assert_dialed url, **options
      else
        assert_refused url, **options
      end
    end

    # URI won't parse a host outside ASCII at all, which refuses the Kelvin
    # sign above before any host is compared, so the comparison itself is
    # pinned here.
    refute Cleartext.permits_host?("Kamal.test", Cleartext.development_hosts([ "kamal.test" ])),
      "the Kelvin sign should not fold to k"
    refute Cleartext.permits_host?("kamal.test", Cleartext.development_hosts([ "Kamal.test" ])),
      "a listed Kelvin sign should not fold to k"
  end

  def test_client_logs_the_url_without_its_query_or_userinfo
    lines = Queue.new
    transport = fake_transport
    transport.fail_next_dial(StandardError.new("connection refused"))
    client = ActionCableClient.new("wss://user:SECRET-PASSWORD@cable.example.com/cable?token=SECRET-TOKEN#SECRET-FRAGMENT",
      transport: transport, logger: ->(message) { lines << message },
      initial_backoff: 0.001, longest_backoff: 0.001)
    (@clients ||= []) << client

    connected = connecting(client)
    transport.accept.welcome
    connected.value

    logged = Array.new(lines.size) { lines.pop }.join("\n")
    refute_empty logged, "expected the failed dial to be logged"
    assert_includes logged, "wss://cable.example.com/cable"
    refute_includes logged, "SECRET"
    refute_includes client.inspect, "SECRET"
  end

  def test_redact_url_keeps_the_origin_and_path_only
    {
      "wss://cable.example.com/cable" => "wss://cable.example.com/cable",
      "wss://user:pass@cable.example.com:8443/cable?token=t#fragment" => "wss://cable.example.com:8443/cable",
      "ws://[::1]:3000/cable?token=t" => "ws://[::1]:3000/cable",
      "ws://cable.example.com:bad port/?token=t" => "(unparseable URL)"
    }.each do |url, redacted|
      assert_equal redacted, Cleartext.redact(url), url
    end
  end

  private
    def cleartext_client(url, transport, **options)
      client = ActionCableClient.new(url, transport: transport, logger: test_logger, **options)
      (@clients ||= []) << client

      client
    end

    # Connects a client that ought to dial, plays the welcome, and hands back
    # the transport it dialed.
    def assert_dialed(url, **options)
      transport = fake_transport
      client = cleartext_client(url, transport, **options)

      connected = connecting(client)
      transport.accept.welcome
      connected.value

      transport
    end

    # Connects a client that ought to stop before it dials.
    def assert_refused(url, message = url, **options)
      transport = fake_transport
      client = cleartext_client(url, transport, **options)

      assert_kind_of CleartextCredentialsError, connecting(client).error, message
      assert_kind_of CleartextCredentialsError, client.error, message
      assert_nil transport.dialed_with, "#{message}: expected no dial"
    end
end
