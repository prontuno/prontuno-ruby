# frozen_string_literal: true

require "test_helper"

class WebhookVerificationTest < Minitest::Test
  TIMESTAMP = 1_719_230_400
  SECRET = "whsec_test"
  BODY = JSON.generate(
    event_id: "evt_123",
    webhook_id: "whk_123",
    type: "email.delivered",
    created_at: "2026-06-28T11:20:58.412Z",
    data: { email_id: "email_123" }
  )

  def sign(body, timestamp: TIMESTAMP, secret: SECRET)
    "t=#{timestamp},v1=#{OpenSSL::HMAC.hexdigest("SHA256", secret, "#{timestamp}.#{body}")}"
  end

  def verify(body, signature, secret = SECRET, **options)
    Prontuno::Webhook.verify_signature(body, signature, secret, **options)
  end

  def construct(body, signature = sign(body), **options)
    Prontuno::Webhook.construct_event(body, signature, SECRET, now: TIMESTAMP, **options)
  end

  def test_verifies_the_exact_raw_payload_and_constructs_an_event
    assert verify(BODY, sign(BODY), now: TIMESTAMP)

    event = construct(BODY)

    assert_equal "email.delivered", event[:type]
    assert_equal "evt_123", event[:event_id]
    assert_equal({ email_id: "email_123" }, event[:data])
  end

  def test_rejects_changed_payloads_and_wrong_secrets
    error = assert_raises(Prontuno::WebhookSignatureVerificationError) { verify("#{BODY}\n", sign(BODY), now: TIMESTAMP) }
    assert_match(/does not match/, error.message)
    assert_raises(Prontuno::WebhookSignatureVerificationError) { verify(BODY, sign(BODY), "whsec_other", now: TIMESTAMP) }
  end

  def test_rejects_stale_and_future_signatures
    [TIMESTAMP + 301, TIMESTAMP - 301].each do |now|
      error = assert_raises(Prontuno::WebhookSignatureVerificationError) { verify(BODY, sign(BODY), now: now) }
      assert_match(/tolerance window/, error.message)
    end
    assert verify(BODY, sign(BODY), now: TIMESTAMP + 300)
    assert verify(BODY, sign(BODY), now: TIMESTAMP + 30, tolerance: 60)
  end

  def test_rejects_non_finite_verification_times
    [Float::NAN, Float::INFINITY, "not-a-time"].each do |now|
      error = assert_raises(Prontuno::WebhookSignatureVerificationError) { verify(BODY, sign(BODY), now: now) }
      assert_match(/verification time must be finite/, error.message)
    end
  end

  def test_accepts_a_time_for_now
    assert verify(BODY, sign(BODY), now: Time.at(TIMESTAMP))
  end

  def test_uses_the_current_time_when_none_is_provided
    now = Time.now.to_i

    assert verify("{}", sign("{}", timestamp: now))
    assert_raises(Prontuno::WebhookSignatureVerificationError) { verify("{}", sign("{}")) }
  end

  def test_skips_the_timestamp_check_when_tolerance_is_zero
    assert verify("{}", sign("{}"), tolerance: 0)
  end

  def test_rejects_invalid_tolerances
    [-1, Float::NAN, "300"].each do |tolerance|
      error = assert_raises(Prontuno::WebhookSignatureVerificationError) do
        verify(BODY, sign(BODY), now: TIMESTAMP, tolerance: tolerance)
      end
      assert_match(/non-negative/, error.message)
    end
  end

  def test_validates_inputs_and_signature_format
    [
      ["{}", "", SECRET, /Missing Prontuno-Signature/],
      ["{}", nil, SECRET, /Missing Prontuno-Signature/],
      ["{}", sign("{}"), "", /secret is required/],
      ["{}", sign("{}"), nil, /secret is required/],
      [nil, sign("{}"), SECRET, /payload must be a String/],
      ["{}", "t=abc,v1=00", SECRET, /invalid format/],
      ["{}", "t=0,v1=00", SECRET, /invalid format/],
      ["{}", "t=-5,v1=00", SECRET, /invalid format/],
      ["{}", "t=#{TIMESTAMP}", SECRET, /invalid format/],
      ["{}", "v1=#{"0" * 64}", SECRET, /invalid format/],
      ["{}", "garbage", SECRET, /invalid format/],
      ["{}", "t=#{TIMESTAMP},v1=not-hex", SECRET, /does not match/],
      ["{}", "t=#{TIMESTAMP},v1", SECRET, /does not match/],
      ["{}", "t=#{TIMESTAMP},v1=#{"a" * 63}", SECRET, /does not match/]
    ].each do |body, signature, secret, message|
      error = assert_raises(Prontuno::WebhookSignatureVerificationError, signature.inspect) do
        verify(body, signature, secret, now: TIMESTAMP)
      end
      assert_match message, error.message
    end
  end

  def test_accepts_any_matching_v1_signature_and_whitespace
    good = OpenSSL::HMAC.hexdigest("SHA256", SECRET, "#{TIMESTAMP}.#{BODY}")
    header = "t=#{TIMESTAMP}, v1=#{"0" * 64}, v1=#{good.upcase}, v0=ignored"

    assert verify(BODY, header, now: TIMESTAMP)
  end

  def test_verifies_binary_and_utf8_bodies
    body = JSON.generate(BODY_WITH_UNICODE)

    assert verify(body.b, sign(body), now: TIMESTAMP)
    assert_equal "Olá ✓", construct(body.b, sign(body))[:data][:subject]
  end
  BODY_WITH_UNICODE = { event_id: "e", webhook_id: "w", type: "email.sent", created_at: "2026-06-28T11:20:58.412Z",
                        data: { subject: "Olá ✓" } }.freeze

  def test_client_helpers_do_not_need_a_request
    client = Prontuno::Client.new("test")

    assert client.webhooks.verify_signature(BODY, sign(BODY), SECRET, now: TIMESTAMP)
    %w[email.expired email.complained].each do |type|
      body = JSON.generate(event_id: "evt_2", webhook_id: "whk_1", type: type, created_at: "2026-06-28T11:20:58.412Z",
                           data: { email_id: "email_2" })
      event = client.webhooks.construct_event(body, sign(body), SECRET, now: TIMESTAMP)

      assert_equal type, event[:type]
    end
  end

  def test_passes_through_event_types_this_sdk_version_does_not_know
    body = JSON.generate(event_id: "evt_3", webhook_id: "whk_1", type: "email.opened",
                         created_at: "2026-06-28T11:20:58.412Z", data: { email_id: "email_3" })

    assert_equal "email.opened", construct(body)[:type]
    refute_includes Prontuno::Webhook::EVENT_TYPES, "email.opened"
    assert_equal 7, Prontuno::Webhook::EVENT_TYPES.length
  end

  def test_rejects_signed_payloads_that_are_not_valid_events
    valid = { event_id: "e", webhook_id: "w", type: "email.sent", created_at: "c", data: {} }
    bodies = ["not json", "[]", "null", "\xff".b, JSON.generate(event_id: "evt_1", webhook_id: "whk_1", type: "other")]
    bodies += %i[event_id webhook_id type created_at].map { |key| JSON.generate(valid.merge(key => 1)) }
    bodies << JSON.generate(valid.merge(type: ""))
    bodies << JSON.generate(valid.merge(data: []))
    bodies << JSON.generate(valid.merge(data: nil))

    bodies.each do |body|
      assert_raises(Prontuno::WebhookPayloadError, body) { construct(body) }
    end
    assert_kind_of Hash, construct(JSON.generate(valid))
  end

  def test_construct_event_verifies_before_parsing
    assert_raises(Prontuno::WebhookSignatureVerificationError) { construct("not json", sign("other")) }
  end

  def test_does_not_mutate_the_payload
    body = BODY.b

    construct(body)

    assert_equal Encoding::BINARY, body.encoding
  end
end
