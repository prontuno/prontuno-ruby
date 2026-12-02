# frozen_string_literal: true

require "test_helper"

class EmailsTest < Minitest::Test
  def test_send_batch_wraps_emails_and_encodes_attachments
    client, transport, = build_client(->(*) { json_response({ emails: [[]] }, status: 202) })
    client.emails.send_batch(
      [
        EMAIL.merge(attachments: [
                      { filename: "a.txt", content: "aGk=", encoding: "base64" },
                      { "filename" => "b.txt", "content" => "hi".b },
                      { filename: "c.txt", content: StringIO.new("hi") },
                      { filename: "d.txt", content: "plain text", encoding: "utf8", content_type: "text/plain" }
                    ])
      ],
      idempotency_key: "batch-1"
    )

    assert_equal "POST #{BASE}/emails/batch", transport.lines[0]
    assert_equal [
      { "filename" => "a.txt", "content" => "aGk=", "encoding" => "base64" },
      { "filename" => "b.txt", "content" => "aGk=", "encoding" => "base64" },
      { "filename" => "c.txt", "content" => "aGk=", "encoding" => "base64" },
      { "filename" => "d.txt", "content" => "plain text", "encoding" => "utf8", "content_type" => "text/plain" }
    ], transport.bodies[0]["emails"][0]["attachments"]
    assert_equal "batch-1", transport.header(0, "Idempotency-Key")
  end

  def test_send_passes_email_fields_through_with_string_or_symbol_keys
    client, transport, = build_client(->(*) { json_response({ emails: [] }, status: 202) })
    client.emails.send({
                         "from" => "a@example.com",
                         :to => ["b@example.com", "c@example.com"],
                         :cc => "d@example.com",
                         :reply_to => "support@example.com",
                         :subject => "Hi",
                         :html => "<p>Hi</p>",
                         :headers => { "X-Entity-Ref-ID" => "123" }
                       })

    assert_equal({
                   "from" => "a@example.com",
                   "to" => ["b@example.com", "c@example.com"],
                   "cc" => "d@example.com",
                   "reply_to" => "support@example.com",
                   "subject" => "Hi",
                   "html" => "<p>Hi</p>",
                   "headers" => { "X-Entity-Ref-ID" => "123" }
                 }, transport.bodies[0])
  end

  def test_encodes_binary_file_contents
    bytes = (0..255).map(&:chr).join.b
    client, transport, = build_client(->(*) { json_response({ emails: [] }, status: 202) })
    client.emails.send(EMAIL.merge(attachments: [{ filename: "bytes.bin", content: bytes }]))

    assert_equal bytes, transport.bodies[0]["attachments"][0]["content"].unpack1("m0")
  end

  def test_explains_how_to_pass_an_email_without_braces
    client, transport, = build_client
    error = assert_raises(ArgumentError) { client.emails.send(from: "a@example.com", to: "b@example.com") }
    assert_match(/Pass the email as a Hash in braces/, error.message)
    assert_raises(ArgumentError) { client.emails.send_batch }
    assert_empty transport.requests
  end

  def test_rejects_malformed_email_input
    client, transport, = build_client
    assert_raises(ArgumentError) { client.emails.send("nope") }
    assert_raises(ArgumentError) { client.emails.send_batch(EMAIL) }
    assert_raises(ArgumentError) { client.emails.send(EMAIL.merge(attachments: "nope")) }
    assert_raises(ArgumentError) { client.emails.send(EMAIL.merge(attachments: ["nope"])) }
    assert_empty transport.requests
  end

  def test_retrieves_an_email_with_its_bodies_and_attachments_using_the_management_key
    body = { id: "email_1", status: "delivered", text: "Attached.", html: nil, attachments: [{ id: "att_1" }] }
    client, transport, = build_client(->(*) { json_response(body) }, api_key: nil, sending_key: "send",
                                                                     management_key: "manage")

    assert_equal body, client.emails.retrieve("email_1")
    assert_equal "GET #{BASE}/emails/email_1", transport.lines[0]
    assert_equal "Bearer manage", transport.header(0, "Authorization")
  end

  def test_lists_with_filters_and_iterates_pages
    responder = lambda do |request, _|
      if request.url.include?("cursor=next")
        page([{ id: "email_2" }])
      else
        page([{ id: "email_1" }], has_more: true, next_cursor: "next")
      end
    end
    client, transport, = build_client(responder)

    ids = client.emails.list_all(limit: 1, status: "delivered", domain_id: "dom_1").map { |email| email[:id] }

    assert_equal %w[email_1 email_2], ids
    assert_equal "#{BASE}/emails?limit=1&domain_id=dom_1&status=delivered", transport.requests[0].url
    assert_equal "#{BASE}/emails?limit=1&cursor=next&domain_id=dom_1&status=delivered", transport.requests[1].url
  end
end

class SentEmailAttachmentsTest < Minitest::Test
  def test_lists_retrieves_and_iterates_attachments
    client, transport, = build_client(sequence(
                                        page([{ id: "att_1" }], limit: 2),
                                        page([{ id: "att_1" }], has_more: true, next_cursor: "c2"),
                                        page([{ id: "att_2" }]),
                                        json_response({ id: "att_1", download_url: nil })
                                      ))

    assert_equal [{ id: "att_1" }], client.emails.attachments.list("email_1", limit: 2, cursor: "c1")[:data]
    assert_equal(%w[att_1 att_2], client.emails.attachments.list_all("email_1", limit: 1).map { |item| item[:id] })
    assert_nil client.emails.attachments.retrieve("email_1", "att_1")[:download_url]
    assert_equal [
      "GET #{BASE}/emails/email_1/attachments?limit=2&cursor=c1",
      "GET #{BASE}/emails/email_1/attachments?limit=1",
      "GET #{BASE}/emails/email_1/attachments?limit=1&cursor=c2",
      "GET #{BASE}/emails/email_1/attachments/att_1"
    ], transport.lines
  end

  def test_surfaces_unavailable_attachments
    client, = build_client(->(*) { error_response(403, "attachment_unavailable") })

    error = assert_raises(Prontuno::ApiError) { client.emails.attachments.retrieve("email_1", "att_1") }
    assert_equal "attachment_unavailable", error.code
  end

  def test_validates_identifiers_before_any_request
    client, transport, = build_client
    error = assert_raises(Prontuno::ConfigError) { client.emails.attachments.retrieve("email_1", "") }
    assert_match(/attachment identifier is required/, error.message)
    assert_raises(Prontuno::ConfigError) { client.emails.attachments.list_all("") }
    assert_empty transport.requests
  end
end

class DomainsAndSuppressionsTest < Minitest::Test
  def test_domain_calls
    client, transport, = build_client(sequence(json_response({ id: "dom_1", dns_records: [] }, status: 201),
                                               json_response({ id: "dom_1" }),
                                               page([{ id: "dom_1" }]),
                                               json_response({ id: "dom_2" })))

    assert_equal "dom_1", client.domains.create(domain: "mg.example.com")[:id]
    client.domains.retrieve("dom_1")
    client.domains.list(limit: 50)
    client.domains.create({ domain: "other.example.com" }, timeout: 5)

    assert_equal [
      "POST #{BASE}/domains",
      "GET #{BASE}/domains/dom_1",
      "GET #{BASE}/domains?limit=50",
      "POST #{BASE}/domains"
    ], transport.lines
    assert_equal({ "domain" => "mg.example.com" }, transport.bodies[0])
    assert_equal({ "domain" => "other.example.com" }, transport.bodies[3])
    assert_equal 5, transport.requests[3].timeout
  end

  def test_suppression_calls
    client, transport, = build_client(sequence(json_response({ id: "sup_1" }, status: 201),
                                               json_response({ id: "sup_1" }),
                                               nil,
                                               page([], limit: 10)))

    client.suppressions.create(email: "x@example.com")
    client.suppressions.retrieve("user+tag@example.com")

    assert_nil client.suppressions.delete("x@example.com")
    client.suppressions.list(limit: 10, email: "x@example.com")

    assert_equal [
      "POST #{BASE}/suppressions",
      "GET #{BASE}/suppressions/user%2Btag%40example.com",
      "DELETE #{BASE}/suppressions/x%40example.com",
      "GET #{BASE}/suppressions?limit=10&email=x%40example.com"
    ], transport.lines
    assert_equal({ "email" => "x@example.com" }, transport.bodies[0])
  end

  def test_suppression_list_all_passes_the_email_filter
    client, transport, = build_client(->(*) { page([{ id: "sup_1" }]) })

    assert_equal 1, client.suppressions.list_all(email: "x@example.com").count
    assert_equal "#{BASE}/suppressions?email=x%40example.com", transport.requests[0].url
  end

  def test_create_requires_a_hash
    client, = build_client
    assert_raises(ArgumentError) { client.domains.create("mg.example.com") }
  end
end

class WebhookManagementTest < Minitest::Test
  WEBHOOK = {
    id: "whk_1", name: "Production", url: "https://example.com/hooks", events: ["email.delivered"],
    domain_id: nil, is_global: true, is_enabled: true, created_at: "2026-06-28T11:20:58.412Z"
  }.freeze

  def test_creates_retrieves_updates_rotates_and_deletes_webhooks
    client, transport, = build_client(sequence(json_response(WEBHOOK.merge(secret: "whsec_1"), status: 201),
                                               json_response(WEBHOOK),
                                               json_response(WEBHOOK.merge(is_enabled: false)),
                                               json_response({ id: "whk_1", secret: "whsec_2" }),
                                               nil), max_retries: 0)

    created = client.webhooks.create(name: "Production", url: "https://example.com/hooks", events: ["email.delivered"])

    assert_equal "whsec_1", created[:secret]
    assert_equal "whk_1", client.webhooks.retrieve("whk_1")[:id]
    refute client.webhooks.update("whk_1", is_enabled: false)[:is_enabled]
    assert_equal "whsec_2", client.webhooks.rotate_secret("whk_1")[:secret]
    assert_nil client.webhooks.delete("whk_1")

    assert_equal [
      "POST #{BASE}/webhooks",
      "GET #{BASE}/webhooks/whk_1",
      "PATCH #{BASE}/webhooks/whk_1",
      "POST #{BASE}/webhooks/whk_1/rotate-secret",
      "DELETE #{BASE}/webhooks/whk_1"
    ], transport.lines
    assert_equal({ "name" => "Production", "url" => "https://example.com/hooks", "events" => ["email.delivered"] },
                 transport.bodies[0])
    assert_equal({ "is_enabled" => false }, transport.bodies[2])
    assert_nil transport.requests[3].body
  end

  def test_sends_is_global_with_domain_id_when_switching_scope
    client, transport, = build_client(->(*) { json_response(WEBHOOK) })

    client.webhooks.update("whk_1", is_global: false, domain_id: "dom_1")
    client.webhooks.update("whk_1", { is_global: true, domain_id: nil }, headers: { "x-trace" => "1" })

    assert_equal [{ "is_global" => false, "domain_id" => "dom_1" }, { "is_global" => true, "domain_id" => nil }],
                 transport.bodies
    assert_equal "1", transport.requests[1].headers["x-trace"]
  end

  def test_lists_webhooks_across_pages
    client, transport, = build_client(sequence(page([WEBHOOK], has_more: true, next_cursor: "c2"),
                                               page([WEBHOOK.merge(id: "whk_2")])))

    ids = []
    result = client.webhooks.list_all(limit: 1) { |item| ids << item[:id] }

    assert_nil result
    assert_equal %w[whk_1 whk_2], ids
    assert_equal "#{BASE}/webhooks?limit=1&cursor=c2", transport.requests[1].url
  end
end

class CredentialsTest < Minitest::Test
  API_KEY = { id: "key_1", name: "Production sender", type: "sending", scopes: ["email:send"],
              domain_id: "dom_1", status: "active" }.freeze
  SMTP = { id: "smtp_1", name: "Legacy app", domain_id: "dom_1", username: "pno_smtp_1", status: "active" }.freeze

  def test_creates_retrieves_and_revokes_api_keys
    client, transport, = build_client(sequence(json_response(API_KEY.merge(key: "pno_sk_secret"), status: 201),
                                               json_response(API_KEY),
                                               nil,
                                               json_response(API_KEY.merge(type: "mcp", key: "a"), status: 201)))

    assert_equal "pno_sk_secret", client.api_keys.create(name: "Production sender", type: "sending",
                                                         domain_id: "dom_1")[:key]
    assert_equal "email:send", client.api_keys.retrieve("key_1")[:scopes][0]
    assert_nil client.api_keys.revoke("key_1")
    client.api_keys.create(name: "Agent", type: "mcp", allow_email_sending: true, domain_id: "dom_1")

    assert_equal [
      "POST #{BASE}/api-keys",
      "GET #{BASE}/api-keys/key_1",
      "DELETE #{BASE}/api-keys/key_1",
      "POST #{BASE}/api-keys"
    ], transport.lines
    assert_equal({ "name" => "Production sender", "type" => "sending", "domain_id" => "dom_1" }, transport.bodies[0])
    assert_equal({ "name" => "Agent", "type" => "mcp", "allow_email_sending" => true, "domain_id" => "dom_1" },
                 transport.bodies[3])
  end

  def test_lists_api_keys_with_status_and_type_filters_across_pages
    client, transport, = build_client(sequence(page([API_KEY], has_more: true, next_cursor: "c2"),
                                               page([API_KEY.merge(id: "key_2")]),
                                               page([])))

    assert_equal(%w[key_1 key_2],
                 client.api_keys.list_all(limit: 1, status: "all", type: "sending").map { |key| key[:id] })
    client.api_keys.list(status: "revoked")

    assert_equal [
      "GET #{BASE}/api-keys?limit=1&status=all&type=sending",
      "GET #{BASE}/api-keys?limit=1&cursor=c2&status=all&type=sending",
      "GET #{BASE}/api-keys?status=revoked"
    ], transport.lines
  end

  def test_creates_retrieves_resets_and_revokes_smtp_credentials
    client, transport, = build_client(sequence(json_response(SMTP.merge(password: "first"), status: 201),
                                               json_response(SMTP),
                                               json_response(SMTP.merge(password: "second")),
                                               nil))

    created = client.smtp_credentials.create(name: "Legacy app", domain_id: "dom_1")

    assert_equal "first", created[:password]
    assert_equal "Legacy app", client.smtp_credentials.retrieve("smtp_1")[:name]
    assert_equal "second", client.smtp_credentials.reset_password("smtp_1")[:password]
    assert_nil client.smtp_credentials.revoke("smtp_1")

    assert_equal [
      "POST #{BASE}/smtp-credentials",
      "GET #{BASE}/smtp-credentials/smtp_1",
      "POST #{BASE}/smtp-credentials/smtp_1/reset-password",
      "DELETE #{BASE}/smtp-credentials/smtp_1"
    ], transport.lines
    assert_equal({ "name" => "Legacy app", "domain_id" => "dom_1" }, transport.bodies[0])
    assert_nil transport.requests[2].body
  end

  def test_lists_smtp_credentials_with_a_status_filter
    client, transport, = build_client(->(*) { page([SMTP], limit: 10) })

    assert_equal "smtp_1", client.smtp_credentials.list(limit: 10, status: "revoked")[:data][0][:id]
    assert_equal 1, client.smtp_credentials.list_all(status: "all").to_a.length
    assert_equal [
      "GET #{BASE}/smtp-credentials?limit=10&status=revoked",
      "GET #{BASE}/smtp-credentials?status=all"
    ], transport.lines
  end
end

class UsageTest < Minitest::Test
  USAGE = {
    subscription: { plan: "standard", status: "active", is_active: true, recipients_remaining: 371_550 },
    credits: { balance: 25_000, expires_at: nil },
    limits: { domains: { used: 12, limit: 1000 }, shared_teams: nil }
  }.freeze

  def test_retrieves_usage_with_the_management_key
    client, transport, = build_client(->(*) { json_response(USAGE) }, api_key: nil, sending_key: "send",
                                                                      management_key: "manage")

    assert_equal USAGE, client.usage.retrieve
    assert_equal "GET #{BASE}/usage", transport.lines[0]
    assert_equal "Bearer manage", transport.header(0, "Authorization")
  end

  def test_requires_a_management_key
    client, = build_client(api_key: nil, sending_key: "send")

    error = assert_raises(Prontuno::ConfigError) { client.usage.retrieve }
    assert_match(%r{GET /usage requires a management API key}, error.message)
  end
end

class IdentifierTest < Minitest::Test
  def test_rejects_empty_and_dot_segment_identifiers_before_any_request
    client, transport, = build_client

    ["", " ", ".", "..", nil, 123].each do |id|
      assert_raises(Prontuno::ConfigError) { client.webhooks.delete(id) }
    end
    error = assert_raises(Prontuno::ConfigError) { client.api_keys.revoke("") }
    assert_equal "A API key identifier is required", error.message
    assert_empty transport.requests
  end

  def test_percent_encodes_identifiers_as_a_single_path_segment
    client, transport, = build_client
    client.domains.retrieve("a/b?c#d")
    client.suppressions.retrieve("ünï@example.com")
    client.domains.retrieve("...")

    assert_equal [
      "GET #{BASE}/domains/a%2Fb%3Fc%23d",
      "GET #{BASE}/suppressions/%C3%BCn%C3%AF%40example.com",
      "GET #{BASE}/domains/..."
    ], transport.lines
  end
end

class PaginationTest < Minitest::Test
  RESOURCES = %i[emails domains suppressions webhooks api_keys smtp_credentials].freeze

  def test_rejects_cursor_cycles_on_every_resource
    RESOURCES.each do |name|
      client, transport, = build_client(->(*) { page([], has_more: true, next_cursor: "repeat") }, max_retries: 0)

      error = assert_raises(Prontuno::ConnectionError) { client.public_send(name).list_all(limit: 1).first }
      assert_match(/repeated pagination cursor/, error.message)
      assert_equal 2, transport.requests.length
    end
  end

  def test_rejects_a_next_cursor_equal_to_the_starting_cursor
    client, transport, = build_client(->(*) { page([{ id: "dom_1" }], has_more: true, next_cursor: "start") })

    assert_raises(Prontuno::ConnectionError) { client.domains.list_all(cursor: "start").to_a }
    assert_equal 1, transport.requests.length
  end

  def test_bounds_the_number_of_pages
    counter = 0
    client, transport, = build_client(lambda do |*|
      counter += 1
      page([], has_more: true, next_cursor: "c#{counter}")
    end)

    error = assert_raises(Prontuno::ConnectionError) { client.emails.list_all(max_pages: 1).to_a }
    assert_match(/exceeded the maximum of 1 pages/, error.message)

    assert_raises(Prontuno::ConnectionError) { client.emails.list_all(max_pages: 3).to_a }
    assert_equal 4, transport.requests.length
  end

  def test_validates_max_pages_eagerly
    client, transport, = build_client

    [0, -1, 1.5, "10"].each do |max_pages|
      assert_raises(Prontuno::ConfigError) { client.emails.list_all(max_pages: max_pages) }
    end
    assert_empty transport.requests
  end

  def test_rejects_more_results_without_a_next_cursor
    ["", nil].each do |cursor|
      client, = build_client(->(*) { page([], has_more: true, next_cursor: cursor) })

      error = assert_raises(Prontuno::ConnectionError) { client.emails.list_all.to_a }
      assert_match(/more results without a next cursor/, error.message)
    end
  end

  def test_stops_when_has_more_is_false_even_with_a_cursor
    client, transport, = build_client(->(*) { page([], next_cursor: "ignored") })

    assert_empty client.emails.list_all.to_a
    assert_equal 1, transport.requests.length
  end

  def test_tolerates_missing_pagination_metadata
    client, transport, = build_client(->(*) { json_response({ data: [{ id: "dom_1" }] }) })

    assert_equal [{ id: "dom_1" }], client.domains.list_all.to_a
    assert_equal 1, transport.requests.length
  end

  def test_resumes_from_a_starting_cursor
    client, transport, = build_client(->(*) { page([{ id: "dom_2" }]) })

    assert_equal [{ id: "dom_2" }], client.domains.list_all(cursor: "start").to_a
    assert_equal "#{BASE}/domains?cursor=start", transport.requests[0].url
  end

  def test_fetches_pages_lazily
    client, transport, = build_client(sequence(page([{ id: "a" }, { id: "b" }], has_more: true, next_cursor: "c2"),
                                               page([{ id: "c" }])))
    enumerator = client.domains.list_all

    assert_empty transport.requests
    assert_equal [{ id: "a" }], enumerator.lazy.first(1)
    assert_equal 1, transport.requests.length
  end

  def test_each_iteration_starts_over
    client, transport, = build_client(lambda { |request, _|
      request.url.include?("c2") ? page([{ id: "b" }]) : page([{ id: "a" }], has_more: true, next_cursor: "c2")
    })
    enumerator = client.domains.list_all

    assert_equal 2, enumerator.count
    assert_equal 2, enumerator.count
    assert_equal 4, transport.requests.length
  end

  def test_passes_request_options_to_every_page
    client, transport, = build_client(sequence(page([], has_more: true, next_cursor: "c2"), page([])))
    client.webhooks.list_all(headers: { "x-trace" => "1" }, timeout: 3).to_a

    assert_equal(%w[1 1], transport.requests.map { |request| request.headers["x-trace"] })
    assert_equal [3, 3], transport.requests.map(&:timeout)
  end
end
