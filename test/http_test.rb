# frozen_string_literal: true

require "test_helper"

class RequestTest < Minitest::Test
  def test_sends_an_email_with_auth_idempotency_and_binary_attachments
    response = json_response(
      { emails: [{ id: "email_123", to: "ada@example.com" }] },
      status: 202,
      headers: {
        "X-Request-Id" => "req_123",
        "RateLimit-Limit" => "100",
        "RateLimit-Remaining" => "99",
        "RateLimit-Reset" => "42"
      }
    )
    client, transport, = build_client(->(*) { response }, api_key: "  pno_sk_test  ",
                                                          base_url: "https://example.test/v1/")

    result = client.emails.send(
      {
        from: "Prontuno <hello@example.com>",
        to: "ada@example.com",
        subject: "Welcome",
        text: "Hello",
        attachments: [{ filename: "hello.txt", content: "hello".b }]
      },
      idempotency_key: "send_123"
    )

    request = transport.requests[0]

    assert_equal "POST", request.http_method
    assert_equal "https://example.test/v1/emails", request.url
    assert_equal "Bearer pno_sk_test", request.headers["Authorization"]
    assert_equal "send_123", request.headers["Idempotency-Key"]
    assert_equal "application/json", request.headers["Content-Type"]
    assert_equal "application/json", request.headers["Accept"]
    assert_equal [{ "filename" => "hello.txt", "content" => "aGVsbG8=", "encoding" => "base64" }],
                 transport.bodies[0]["attachments"]
    assert_equal "email_123", result[:emails][0][:id]
    assert_equal Prontuno::ResponseMetadata.new(
      request_id: "req_123",
      rate_limit: Prontuno::RateLimit.new(limit: 100, remaining: 99, reset: 42)
    ), client.last_response
  end

  def test_omits_content_type_and_body_without_a_body
    client, transport, = build_client
    client.domains.retrieve("dom_1")

    assert_nil transport.requests[0].body
    assert_nil transport.header(0, "Content-Type")
    assert_nil transport.header(0, "Idempotency-Key")
  end

  def test_merges_per_request_headers_without_overriding_sdk_headers
    client, transport, = build_client
    client.domains.retrieve("dom_1", headers: { "x-correlation-id" => "job_123", "authorization" => "Bearer evil",
                                                :"user-agent" => "spoof" })

    headers = transport.requests[0].headers

    assert_equal "job_123", headers["x-correlation-id"]
    assert_equal "Bearer test", headers["Authorization"]
    refute headers.key?("authorization")
    assert_equal "prontuno-ruby/#{Prontuno::VERSION}", headers["User-Agent"]
    refute headers.key?("user-agent")
  end

  def test_ignores_an_empty_idempotency_key
    client, transport, = build_client(->(*) { json_response({ emails: [] }, status: 202) })
    client.emails.send(EMAIL, idempotency_key: "")

    assert_nil transport.header(0, "Idempotency-Key")
  end

  def test_rejects_invalid_per_request_options
    client, transport, = build_client
    { timeout: -1, max_retries: -1, max_response_size: 0, headers: "nope" }.each do |name, value|
      error = assert_raises(Prontuno::ConfigError) { client.emails.retrieve("email_1", name => value) }
      assert_match(/#{name}/, error.message)
    end
    assert_raises(Prontuno::ConfigError) { client.emails.send(EMAIL, idempotency_key: 123) }
    assert_empty transport.requests
  end

  def test_rejects_unknown_per_request_options
    client, transport, = build_client
    error = assert_raises(ArgumentError) { client.domains.list(nope: 1) }
    assert_match(/nope/, error.message)
    # Idempotency keys are only accepted where the API supports them.
    assert_raises(ArgumentError) { client.webhooks.rotate_secret("whk_1", idempotency_key: "k") }
    assert_empty transport.requests
  end

  def test_per_request_options_override_client_defaults
    client, transport, = build_client(timeout: 10)
    client.emails.retrieve("email_1", timeout: 2.5, max_response_size: 2048)

    assert_in_delta 2.5, transport.requests[0].timeout
    assert_equal 2048, transport.requests[0].max_response_size

    client.emails.retrieve("email_1")

    assert_equal 10, transport.requests[1].timeout
    assert_equal 10 * 1024 * 1024, transport.requests[1].max_response_size
  end

  def test_skips_nil_query_values
    client, transport, = build_client(->(*) { page([]) })
    client.emails.list(limit: 10, status: nil, domain_id: "dom 1")

    assert_equal "#{BASE}/emails?limit=10&domain_id=dom+1", transport.requests[0].url
  end
end

class ResponseHandlingTest < Minitest::Test
  def test_returns_symbolized_hashes
    client, = build_client(->(*) { json_response({ id: "email_1", attachments: [{ id: "att_1" }] }) })

    assert_equal({ id: "email_1", attachments: [{ id: "att_1" }] }, client.emails.retrieve("email_1"))
  end

  def test_rejects_empty_and_invalid_successful_responses
    [raw_response(nil), raw_response(""), raw_response("not json")].each do |response|
      client, transport, = build_client(->(*) { response }, max_retries: 0)
      assert_raises(Prontuno::ConnectionError) { client.emails.retrieve("email_1") }
      assert_equal 1, transport.requests.length
    end
  end

  def test_retries_invalid_successful_responses_for_safe_requests
    client, transport, = build_client(sequence(raw_response("not json"), json_response({ id: "email_1" })))

    assert_equal({ id: "email_1" }, client.emails.retrieve("email_1"))
    assert_equal 2, transport.requests.length
  end

  def test_normalizes_error_bodies_that_are_empty_non_json_or_not_objects
    [
      [raw_response("", status: 404), "api_error", false, "Prontuno API request failed with status 404"],
      [raw_response("Bad gateway", status: 502), "invalid_response", false, "Bad gateway"],
      [json_response(["unexpected"], status: 503), "api_error", true, "Prontuno API request failed with status 503"],
      [json_response({ error: "text" }, status: 400), "api_error", false, "Prontuno API request failed with status 400"]
    ].each do |response, code, retryable, message|
      client, = build_client(->(*) { response }, max_retries: 0)
      error = assert_raises(Prontuno::ApiError) { client.emails.retrieve("email_1") }
      assert_equal code, error.code
      assert_equal retryable, error.retryable?
      assert_equal message, error.message
    end
  end

  def test_exposes_structured_api_errors
    response = json_response(
      {
        error: { code: "validation_failed", message: "Request validation failed", suggested_action: "fix_input" },
        errors: [{ code: "missing_subject", message: "subject is required", field: "subject" }]
      },
      status: 400,
      headers: { "x-request-id" => "req_error", "Retry-After" => "7.9", "RateLimit-Limit" => "10",
                 "RateLimit-Remaining" => "0", "RateLimit-Reset" => "30" }
    )
    client, = build_client(->(*) { response }, max_retries: 0)

    error = assert_raises(Prontuno::ApiError) { client.emails.send(EMAIL.merge(subject: "")) }
    assert_kind_of Prontuno::Error, error
    assert_equal 400, error.status
    assert_equal "validation_failed", error.code
    assert_equal "Request validation failed", error.message
    assert_equal "req_error", error.request_id
    refute error.retryable
    assert_equal "fix_input", error.suggested_action
    assert_equal "subject", error.details[0][:field]
    assert_equal "validation_failed", error.body[:error][:code]
    assert_equal "req_error", error.headers["x-request-id"]
    assert_equal 7, error.retry_after
    assert_equal Prontuno::RateLimit.new(limit: 10, remaining: 0, reset: 30), error.rate_limit
    assert_equal "req_error", client.last_response.request_id
  end

  def test_fills_in_a_missing_error_code_or_message
    client, = build_client(->(*) { json_response({ error: { retryable: true } }, status: 400) }, max_retries: 0)
    error = assert_raises(Prontuno::ApiError) { client.domains.list }

    assert_equal "api_error", error.code
    assert_equal "Prontuno API request failed with status 400", error.message
    assert_predicate error, :retryable?
  end

  def test_joins_repeated_response_headers
    response = raw_response('{"id":"x"}', headers: { "X-Request-Id" => "a", "x-request-id" => "b" })
    client, = build_client(->(*) { response })
    client.domains.retrieve("dom_1")

    assert_equal "a, b", client.last_response.request_id
  end

  def test_error_retryable_defaults_from_status
    client, = build_client(->(*) { error_response(500, "internal_error") }, max_retries: 0)
    error = assert_raises(Prontuno::ApiError) { client.emails.retrieve("email_1") }

    assert_predicate error, :retryable?
    assert_nil error.retry_after
    assert_nil error.request_id
    assert_equal Prontuno::RateLimit.new(limit: nil, remaining: nil, reset: nil), error.rate_limit
  end

  def test_returns_nil_for_no_content
    client, = build_client(->(*) { no_content })

    assert_nil client.webhooks.delete("whk_1")
  end

  def test_ignores_non_numeric_rate_limit_headers
    response = json_response({ id: "email_1" }, headers: { "RateLimit-Limit" => "lots", "RateLimit-Remaining" => "5",
                                                           "RateLimit-Reset" => "1.5" })
    client, = build_client(->(*) { response })
    client.emails.retrieve("email_1")

    assert_nil client.last_response.rate_limit.limit
    assert_equal 5, client.last_response.rate_limit.remaining
    assert_in_delta 1.5, client.last_response.rate_limit.reset
  end

  def test_accepts_array_header_values_and_chunked_bodies
    response = Prontuno::Transport::Response.new(
      status: 200,
      headers: { "X-Request-Id" => ["req_1"] },
      body: ["", '{"id":', '"email_1"}']
    )
    client, = build_client(->(*) { response })

    assert_equal({ id: "email_1" }, client.emails.retrieve("email_1"))
    assert_equal "req_1", client.last_response.request_id
  end
end

class ResponseSizeTest < Minitest::Test
  def test_rejects_oversized_responses_without_retrying_them
    response = json_response({ data: "x" * 64 }, headers: { "Content-Length" => "1" })
    client, transport, = build_client(->(*) { response }, max_retries: 2, max_response_size: 32)

    error = assert_raises(Prontuno::ConnectionError) { client.emails.retrieve("email_1") }
    assert_match(/exceeded the maximum size of 32 bytes/, error.message)
    assert_equal 1, transport.requests.length
  end

  def test_rejects_declared_oversized_responses
    response = json_response({ id: "email_1" }, headers: { "Content-Length" => "1024" })
    client, = build_client(->(*) { response }, max_response_size: 32)

    assert_raises(Prontuno::ResponseSizeError) { client.emails.retrieve("email_1") }
  end

  def test_rejects_oversized_chunked_bodies
    response = raw_response(Array.new(10) { "x" * 10 })
    client, transport, = build_client(->(*) { response }, max_response_size: 32)

    assert_raises(Prontuno::ResponseSizeError) { client.emails.retrieve("email_1") }
    assert_equal 1, transport.requests.length
  end

  def test_per_request_size_limit
    client, = build_client(->(*) { json_response({ id: "email_1" }) })

    assert_raises(Prontuno::ResponseSizeError) { client.emails.retrieve("email_1", max_response_size: 5) }
  end

  def test_propagates_size_errors_raised_by_the_transport
    client, transport, = build_client(->(*) { Prontuno::ResponseSizeError.new(10) })

    assert_raises(Prontuno::ResponseSizeError) { client.emails.retrieve("email_1") }
    assert_equal 1, transport.requests.length
  end
end

class RetryTest < Minitest::Test
  def test_retries_get_requests_after_transient_failures
    failure = error_response(500, "internal_server_error", retryable: true, headers: { "Retry-After" => "0" })
    responder = sequence(failure, json_response({ id: "email_1" }))
    client, transport, sleeps = build_client(responder)

    assert_equal({ id: "email_1" }, client.emails.retrieve("email_1"))
    assert_equal 2, transport.requests.length
    assert_equal [0.0], sleeps
  end

  def test_retries_up_to_max_retries_then_raises
    client, transport, sleeps = build_client(->(*) { error_response(503, "unavailable") }, max_retries: 3)

    error = assert_raises(Prontuno::ApiError) { client.domains.list }
    assert_equal 503, error.status
    assert_equal 4, transport.requests.length
    assert_equal 3, sleeps.length
  end

  def test_uses_exponential_backoff_with_jitter
    client, _, sleeps = build_client(->(*) { error_response(503, "unavailable") }, max_retries: 5)

    assert_raises(Prontuno::ApiError) { client.domains.list }
    [0.5, 1, 2, 4, 5].each_with_index do |base, index|
      assert_operator sleeps[index], :>=, base * 0.75
      assert_operator sleeps[index], :<=, base * 1.25
    end
  end

  def test_retries_request_timeout_and_rate_limit_statuses
    [408, 429].each do |status|
      client, transport, = build_client(sequence(error_response(status, "x"), json_response({ id: "dom_1" })))
      client.domains.retrieve("dom_1")

      assert_equal 2, transport.requests.length
    end
  end

  def test_does_not_retry_client_errors
    [400, 401, 403, 404, 409, 422].each do |status|
      client, transport, = build_client(->(*) { error_response(status, "x") })

      assert_raises(Prontuno::ApiError) { client.domains.retrieve("dom_1") }
      assert_equal 1, transport.requests.length
    end
  end

  def test_honours_retry_after_seconds_capped_at_sixty
    client, _, sleeps = build_client(sequence(error_response(429, "rate_limited", headers: { "Retry-After" => "0.05" }),
                                              error_response(429, "rate_limited", headers: { "Retry-After" => "120" }),
                                              json_response({ id: "email_1" })))
    client.emails.retrieve("email_1")

    assert_equal [0.05, 60], sleeps
  end

  def test_honours_http_date_retry_after_headers
    past = (Time.now - 1).httpdate
    future = (Time.now + 30).httpdate
    far = (Time.now + 3600).httpdate
    client, _, sleeps = build_client(sequence(error_response(429, "rate_limited", headers: { "Retry-After" => past }),
                                              error_response(429, "rate_limited", headers: { "Retry-After" => future }),
                                              error_response(429, "rate_limited", headers: { "Retry-After" => far }),
                                              json_response({ id: "email_1" })), max_retries: 3)
    client.emails.retrieve("email_1")

    assert_equal 0, sleeps[0]
    assert_in_delta 30, sleeps[1], 2
    assert_equal 60, sleeps[2]
  end

  def test_falls_back_to_backoff_for_unparseable_retry_after
    client, _, sleeps = build_client(sequence(error_response(503, "x", headers: { "Retry-After" => "soon" }),
                                              json_response({})))
    client.domains.list

    assert_operator sleeps[0], :>=, 0.375
    assert_operator sleeps[0], :<=, 0.625
  end

  def test_retries_network_errors_with_backoff
    client, transport, sleeps = build_client(sequence(Errno::ECONNRESET.new, json_response({ id: "email_1" })),
                                             max_retries: 1)

    assert_equal({ id: "email_1" }, client.emails.retrieve("email_1"))
    assert_equal 2, transport.requests.length
    assert_equal 1, sleeps.length
  end

  def test_wraps_network_errors_for_requests_that_are_not_retried
    cause = SocketError.new("getaddrinfo failed")
    client, transport, = build_client(->(*) { cause })

    error = assert_raises(Prontuno::ConnectionError) { client.domains.create(domain: "example.com") }
    assert_same cause, error.cause
    assert_match(/getaddrinfo failed/, error.message)
    assert_equal 1, transport.requests.length
  end

  def test_rethrows_connection_errors_raised_by_a_custom_transport
    original = Prontuno::ConnectionError.new("custom failure")
    client, = build_client(->(*) { original }, max_retries: 0)

    error = assert_raises(Prontuno::ConnectionError) { client.emails.retrieve("email_1") }
    assert_same original, error
  end

  def test_maps_timeouts_and_retries_timed_out_reads
    client, transport, = build_client(sequence(Net::ReadTimeout.new, json_response({ id: "email_1" })),
                                      timeout: 5, max_retries: 1)

    assert_equal({ id: "email_1" }, client.emails.retrieve("email_1"))
    assert_equal 2, transport.requests.length
  end

  def test_raises_timeout_errors
    client, = build_client(->(*) { Net::OpenTimeout.new }, timeout: 5, max_retries: 0)

    error = assert_raises(Prontuno::TimeoutError) { client.emails.retrieve("email_1") }
    assert_kind_of Prontuno::ConnectionError, error
    assert_equal 5, error.timeout
    assert_match(/timed out after 5s/, error.message)
    assert_kind_of Net::OpenTimeout, error.cause
  end

  def test_does_not_retry_timed_out_sends_without_an_idempotency_key
    client, transport, = build_client(->(*) { Net::ReadTimeout.new })

    assert_raises(Prontuno::TimeoutError) { client.emails.send(EMAIL) }
    assert_equal 1, transport.requests.length
  end

  def test_retries_sends_with_an_idempotency_key
    client, transport, = build_client(sequence(Net::ReadTimeout.new, error_response(502, "bad_gateway"),
                                               json_response({ emails: [] }, status: 202)))
    client.emails.send(EMAIL, idempotency_key: "key-1")

    assert_equal 3, transport.requests.length
    assert_equal(["key-1"] * 3, transport.requests.map { |request| request.headers["Idempotency-Key"] })
  end

  def test_retries_sends_while_the_same_idempotency_key_is_in_progress
    responder = sequence(error_response(409, "idempotency_request_in_progress", retryable: true,
                                                                                headers: { "Retry-After" => "0" }),
                         json_response({ emails: [] }, status: 202))
    client, transport, = build_client(responder, max_retries: 1)
    client.emails.send_batch([EMAIL], idempotency_key: "key-1")

    assert_equal 2, transport.requests.length
  end

  def test_does_not_retry_other_conflicts
    client, transport, = build_client(->(*) { error_response(409, "idempotency_key_reused", retryable: false) })

    assert_raises(Prontuno::ApiError) { client.emails.send(EMAIL, idempotency_key: "key-1") }
    assert_equal 1, transport.requests.length
  end

  def test_does_not_retry_sends_without_an_idempotency_key
    client, transport, = build_client(->(*) { error_response(503, "unavailable") })

    assert_raises(Prontuno::ApiError) { client.emails.send(EMAIL) }
    assert_equal 1, transport.requests.length
  end

  def test_does_not_automatically_retry_non_idempotent_creates_or_updates
    client, transport, = build_client(->(*) { error_response(500, "internal_error", retryable: true) })

    assert_raises(Prontuno::ApiError) { client.domains.create(domain: "example.com") }
    assert_raises(Prontuno::ApiError) { client.webhooks.update("whk_1", name: "x") }
    assert_raises(Prontuno::ApiError) { client.api_keys.create(name: "Admin", type: "management") }
    assert_raises(Prontuno::ApiError) { client.smtp_credentials.reset_password("smtp_1") }
    assert_raises(Prontuno::ApiError) { client.webhooks.rotate_secret("whk_1") }
    assert_equal 5, transport.requests.length
  end

  def test_per_request_max_retries
    client, transport, = build_client(->(*) { error_response(503, "unavailable") })

    assert_raises(Prontuno::ApiError) { client.domains.list(max_retries: 0) }
    assert_equal 1, transport.requests.length
  end
end

class DeleteAfterUncertainAttemptTest < Minitest::Test
  def failure(status, code)
    error_response(status, code, retryable: status >= 500)
  end

  def test_treats_a_404_after_a_server_error_as_success
    client, transport, = build_client(sequence(failure(503, "unavailable"), failure(404, "not_found")),
                                      max_retries: 1)

    assert_nil client.webhooks.delete("whk_1")
    assert_equal 2, transport.requests.length
  end

  def test_treats_a_404_after_a_request_timeout_status_as_success
    client, = build_client(sequence(failure(408, "timeout"), failure(404, "not_found")), max_retries: 1)

    assert_nil client.suppressions.delete("sup_1")
  end

  def test_treats_already_revoked_after_a_network_error_as_success
    client, transport, = build_client(sequence(Errno::ECONNRESET.new, failure(409, "already_revoked")),
                                      max_retries: 1)

    assert_nil client.api_keys.revoke("key_1")
    assert_equal 2, transport.requests.length
  end

  def test_treats_a_404_after_a_timeout_as_success
    client, = build_client(sequence(Net::ReadTimeout.new, failure(404, "not_found")), max_retries: 1)

    assert_nil client.smtp_credentials.revoke("smtp_1")
  end

  def test_still_rejects_a_404_on_the_first_attempt_or_after_a_rate_limit
    client, = build_client(->(*) { failure(404, "not_found") }, max_retries: 1)
    assert_raises(Prontuno::ApiError) { client.webhooks.delete("whk_1") }

    client, transport, = build_client(sequence(failure(429, "rate_limited"), failure(404, "not_found")),
                                      max_retries: 1)
    assert_raises(Prontuno::ApiError) { client.suppressions.delete("sup_1") }
    assert_equal 2, transport.requests.length
  end

  def test_still_rejects_other_conflicts_after_a_server_error
    client, = build_client(sequence(failure(500, "internal_error"), failure(409, "conflict")), max_retries: 1)

    assert_raises(Prontuno::ApiError) { client.smtp_credentials.revoke("smtp_1") }
  end

  def test_surfaces_already_revoked_on_the_first_attempt
    client, = build_client(->(*) { failure(409, "already_revoked") })

    error = assert_raises(Prontuno::ApiError) { client.api_keys.revoke("key_1") }
    assert_equal 409, error.status
    assert_equal "already_revoked", error.code
  end
end
