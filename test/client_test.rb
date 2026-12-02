# frozen_string_literal: true

require "test_helper"

class ClientConfigurationTest < Minitest::Test
  def test_requires_an_api_key
    ["", "   ", nil].each do |key|
      assert_raises(Prontuno::ConfigError) { Prontuno::Client.new(key) }
    end
    assert_raises(Prontuno::ConfigError) { Prontuno::Client.new(api_key: "\t") }
    assert_raises(Prontuno::ConfigError) { Prontuno::Client.new(api_key: 123) }
    error = assert_raises(Prontuno::ConfigError) { Prontuno::Client.new }
    assert_match(/api_key, sending_key, or management_key/, error.message)
  end

  def test_rejects_api_key_passed_twice
    assert_raises(Prontuno::ConfigError) { Prontuno::Client.new("a", api_key: "b") }
  end

  def test_rejects_unknown_client_options
    assert_raises(ArgumentError) { Prontuno::Client.new("test", nope: 1) }
  end

  def test_rejects_invalid_client_options
    [
      { timeout: 0 },
      { timeout: -1 },
      { timeout: Float::NAN },
      { timeout: Float::INFINITY },
      { timeout: "30" },
      { max_retries: -1 },
      { max_retries: 1.5 },
      { max_response_size: 0 },
      { max_response_size: 1.5 },
      { base_url: "not a url" },
      { base_url: "ftp://api.example.com/v1" },
      { base_url: "api.example.com/v1" },
      { base_url: "" },
      { base_url: "http://example.test/v1" },
      { base_url: "http://localhost.example.com/v1" },
      { transport: Object.new },
      { sleeper: Object.new }
    ].each do |options|
      assert_raises(Prontuno::ConfigError, options.inspect) { Prontuno::Client.new("test", **options) }
    end
  end

  def test_requires_https_except_for_loopback_hosts
    error = assert_raises(Prontuno::ConfigError) { Prontuno::Client.new("test", base_url: "http://example.test/v1") }
    assert_match(/base_url must use https/, error.message)

    client, transport, = build_client(base_url: "http://127.0.0.1:3000/v1")
    client.emails.retrieve("email_1")

    assert_equal "http://127.0.0.1:3000/v1/emails/email_1", transport.requests[0].url
  end

  def test_accepts_https_and_loopback_http_base_urls
    {
      "HTTPS://API.example.com/v1" => "https://api.example.com/v1",
      "http://localhost:8000/v1" => "http://localhost:8000/v1",
      "http://[::1]:8000/v1" => "http://[::1]:8000/v1",
      "http://127.0.0.1:8000/v1/" => "http://127.0.0.1:8000/v1",
      "https://example.com" => "https://example.com",
      "https://example.com/" => "https://example.com"
    }.each do |input, expected|
      assert_equal expected, Prontuno::Client.new("test", base_url: input).base_url
    end
  end

  def test_strips_a_trailing_slash_from_the_base_url
    client, transport, = build_client(base_url: "https://example.test/v1/")
    client.domains.retrieve("dom_1")

    assert_equal "https://example.test/v1/domains/dom_1", transport.requests[0].url
  end

  def test_reads_prontuno_base_url_unless_an_explicit_base_url_is_given
    urls = []
    with_env("PRONTUNO_BASE_URL", " https://env.example.com/v1/ ") do
      client, transport, = build_client
      client.emails.retrieve("email_1")
      urls << transport.requests[0].url

      client, transport, = build_client(base_url: "https://option.example.com/v1")
      client.emails.retrieve("email_1")
      urls << transport.requests[0].url
    end
    with_env("PRONTUNO_BASE_URL", "   ") do
      client, transport, = build_client
      client.emails.retrieve("email_1")
      urls << transport.requests[0].url
    end

    with_env("PRONTUNO_BASE_URL", "http://env.example.com/v1") do
      assert_raises(Prontuno::ConfigError) { Prontuno::Client.new("test") }
    end

    assert_equal [
      "https://env.example.com/v1/emails/email_1",
      "https://option.example.com/v1/emails/email_1",
      "https://api.prontuno.net/v1/emails/email_1"
    ], urls
  end

  def test_adds_app_info_after_the_sdk_user_agent
    agents = [nil, "  ", " my-app/1.2.0 "].map do |app_info|
      client, transport, = build_client(app_info: app_info)
      client.domains.retrieve("dom_1")
      transport.header(0, "User-Agent")
    end

    assert_equal [
      "prontuno-ruby/#{Prontuno::VERSION}",
      "prontuno-ruby/#{Prontuno::VERSION}",
      "prontuno-ruby/#{Prontuno::VERSION} my-app/1.2.0"
    ], agents
    ["my-app\r\nX-Injected: 1", "tab\there", 42].each do |app_info|
      error = assert_raises(Prontuno::ConfigError) { Prontuno::Client.new("test", app_info: app_info) }
      assert_match(/app_info must be a single-line String/, error.message)
    end
  end

  def test_inspect_does_not_reveal_keys
    client = Prontuno::Client.new(sending_key: "send_secret", management_key: "manage_secret")

    refute_match(/secret/, client.inspect)
    refute_match(/secret/, client.emails.inspect)
    refute_match(/secret/, client.instance_variable_get(:@http).inspect)
  end

  def test_last_response_is_nil_before_any_request
    assert_nil Prontuno::Client.new("test").last_response
  end
end

class KeyRoutingTest < Minitest::Test
  def key_client(**options)
    responder = lambda do |request, _|
      body = request.http_method == "POST" ? { emails: [] } : { data: [], pagination: {} }
      json_response(body, status: request.http_method == "POST" ? 202 : 200)
    end
    transport = FakeTransport.new(&responder)
    client = Prontuno::Client.new(transport: transport, **options)
    [client, transport]
  end

  def calls(transport)
    transport.requests.map do |request|
      ["#{request.http_method} #{request.url.delete_prefix(BASE)}", request.headers["Authorization"]]
    end
  end

  def test_sends_with_the_sending_key_and_uses_the_management_key_for_everything_else
    client, transport = key_client(sending_key: "send", management_key: "manage")

    client.emails.send(EMAIL)
    client.emails.send_batch([EMAIL])
    client.emails.list
    client.domains.list

    assert_equal [
      ["POST /emails", "Bearer send"],
      ["POST /emails/batch", "Bearer send"],
      ["GET /emails", "Bearer manage"],
      ["GET /domains", "Bearer manage"]
    ], calls(transport)
  end

  def test_uses_a_single_api_key_for_every_request
    client, transport = key_client(api_key: " shared ")

    client.emails.send(EMAIL)
    client.webhooks.list

    assert_equal ["Bearer shared", "Bearer shared"], calls(transport).map(&:last)
  end

  def test_positional_key_shorthand
    transport = FakeTransport.new { json_response({ data: [], pagination: {} }) }
    Prontuno::Client.new("pno_key", transport: transport).domains.list

    assert_equal "Bearer pno_key", transport.header(0, "Authorization")
  end

  def test_role_specific_key_overrides_api_key
    client, transport = key_client(api_key: "shared", sending_key: "send")

    client.emails.send(EMAIL)
    client.suppressions.list

    assert_equal ["Bearer send", "Bearer shared"], calls(transport).map(&:last)
  end

  def test_fails_before_any_request_when_the_needed_key_is_missing
    send_only, transport = key_client(sending_key: "send")
    manage_only, = key_client(management_key: "manage")

    error = assert_raises(Prontuno::ConfigError) { send_only.domains.list }
    assert_match(%r{GET /domains requires a management API key}, error.message)
    assert_match(/management_key/, error.message)
    assert_raises(Prontuno::ConfigError) { send_only.emails.retrieve("email_1") }
    assert_raises(Prontuno::ConfigError) { send_only.usage.retrieve }
    error = assert_raises(Prontuno::ConfigError) { manage_only.emails.send(EMAIL) }
    assert_match(%r{POST /emails requires a sending API key; pass sending_key}, error.message)
    assert_empty transport.requests
  end

  def test_treats_blank_keys_as_unset_and_requires_at_least_one_key
    client, transport = key_client(api_key: "", sending_key: "  ", management_key: "manage")

    assert_raises(Prontuno::ConfigError) { client.emails.send(EMAIL) }
    client.domains.list

    assert_equal "Bearer manage", transport.requests[0].headers["Authorization"]

    [{}, { sending_key: " ", management_key: nil }].each do |options|
      error = assert_raises(Prontuno::ConfigError) { Prontuno::Client.new(**options) }
      assert_match(/api_key, sending_key, or management_key/, error.message)
    end
  end

  def test_with_sending_key_switches_the_sending_key_and_keeps_everything_else
    client, transport = key_client(sending_key: "send-a", management_key: "manage")
    other_domain = client.with_sending_key("send-b")

    other_domain.emails.send(EMAIL)
    other_domain.domains.list
    client.emails.send(EMAIL)

    assert_equal ["Bearer send-b", "Bearer manage", "Bearer send-a"], calls(transport).map(&:last)
    refute_same client, other_domain
    assert_raises(Prontuno::ConfigError) { client.with_sending_key(" ") }
    assert_raises(Prontuno::ConfigError) { client.with_sending_key(nil) }
  end

  def test_with_sending_key_on_a_single_key_client_keeps_that_key_for_management
    client, transport = key_client(api_key: "shared")
    client = client.with_sending_key("send")

    client.emails.send(EMAIL)
    client.domains.list

    assert_equal ["Bearer send", "Bearer shared"], calls(transport).map(&:last)
  end

  def test_with_sending_key_works_on_a_positional_key_client
    transport = FakeTransport.new { json_response({ emails: [] }, status: 202) }
    client = Prontuno::Client.new("shared", transport: transport).with_sending_key("send")
    client.emails.send(EMAIL)

    assert_equal "Bearer send", transport.header(0, "Authorization")
  end
end
