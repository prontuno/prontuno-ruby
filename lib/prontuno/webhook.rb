# frozen_string_literal: true

require "json"
require "openssl"

module Prontuno
  # Verifies signed webhook deliveries. Doesn't need an API key or a client.
  #
  # @example Rack
  #   event = Prontuno::Webhook.construct_event(
  #     request.body.read,
  #     request.get_header("HTTP_PRONTUNO_SIGNATURE"),
  #     ENV.fetch("PRONTUNO_WEBHOOK_SIGNING_SECRET")
  #   )
  module Webhook
    DEFAULT_TOLERANCE = 300
    SIGNATURE_HEADER = "Prontuno-Signature"

    # The event types this SDK version knows about. Others are passed through unchanged.
    EVENT_TYPES = %w[
      email.sent
      email.rejected
      email.deferred
      email.delivered
      email.bounced
      email.expired
      email.complained
    ].freeze

    module_function

    # Checks the `Prontuno-Signature` header against the exact raw request body.
    #
    # @param payload [String] the raw request body, before any parsing
    # @param signature [String] the `Prontuno-Signature` header (`t=<unix>,v1=<hex>`)
    # @param secret [String] the webhook's signing secret
    # @param tolerance [Numeric] maximum signature age in seconds; 0 disables the check
    # @param now [Numeric, Time, nil] the current time, for testing
    # @return [true]
    # @raise [WebhookSignatureVerificationError]
    def verify_signature(payload, signature, secret, tolerance: DEFAULT_TOLERANCE, now: nil)
      raise WebhookSignatureVerificationError, "Missing Prontuno-Signature header" if blank_string?(signature)
      raise WebhookSignatureVerificationError, "A webhook signing secret is required" if blank_string?(secret)
      raise WebhookSignatureVerificationError, "Webhook payload must be a String" unless payload.is_a?(String)

      timestamp, candidates = parse_signature(signature)
      expected = OpenSSL::HMAC.digest("SHA256", secret, "#{timestamp}.".b + payload.b)
      matched = candidates.any? do |candidate|
        candidate.match?(/\A\h{64}\z/) &&
          OpenSSL.fixed_length_secure_compare([candidate].pack("H*"), expected)
      end
      raise WebhookSignatureVerificationError, "Webhook signature does not match the payload" unless matched

      check_timestamp(timestamp, tolerance, now)
      true
    end

    # Verifies the signature, then parses the event (a Hash with symbol keys). Event types
    # added to Prontuno after this SDK version are returned as they are, so handle unknown
    # `type` values with a default branch instead of failing the delivery.
    #
    # @return [Hash] `{ event_id:, webhook_id:, type:, created_at:, data: {...} }`
    # @raise [WebhookSignatureVerificationError, WebhookPayloadError]
    def construct_event(payload, signature, secret, tolerance: DEFAULT_TOLERANCE, now: nil)
      verify_signature(payload, signature, secret, tolerance: tolerance, now: now)

      begin
        event = JSON.parse(payload.dup.force_encoding(Encoding::UTF_8), symbolize_names: true)
      rescue JSON::ParserError, EncodingError
        raise WebhookPayloadError, "Webhook payload is not valid JSON"
      end
      raise WebhookPayloadError, "Webhook payload does not match the Prontuno event schema" unless event?(event)

      event
    end

    def parse_signature(header)
      parts = header.split(",").map { |part| part.strip.split("=", 2) }
      timestamp_value = parts.find { |key, _| key == "t" }&.last
      candidates = parts.filter_map { |key, value| value.to_s if key == "v1" }
      timestamp = timestamp_value.to_s.match?(/\A\d+\z/) ? timestamp_value.to_i : 0

      if timestamp <= 0 || candidates.empty?
        raise WebhookSignatureVerificationError, "Prontuno-Signature header has an invalid format"
      end

      [timestamp, candidates]
    end
    private_class_method :parse_signature

    def check_timestamp(timestamp, tolerance, now)
      unless tolerance.is_a?(Numeric) && tolerance.real? && tolerance.to_f.finite? && tolerance >= 0
        raise WebhookSignatureVerificationError, "Webhook tolerance must be a non-negative number"
      end

      current = if now.is_a?(Time)
                  now.to_r
                else
                  (now.nil? ? Time.now.to_r : now)
                end
      unless current.is_a?(Numeric) && current.real? && current.to_f.finite?
        raise WebhookSignatureVerificationError, "Webhook verification time must be finite"
      end
      return unless tolerance.positive? && (current - timestamp).abs > tolerance

      raise WebhookSignatureVerificationError, "Webhook signature timestamp is outside the tolerance window"
    end
    private_class_method :check_timestamp

    def event?(value)
      value.is_a?(Hash) &&
        value[:event_id].is_a?(String) &&
        value[:webhook_id].is_a?(String) &&
        value[:type].is_a?(String) && !value[:type].empty? &&
        value[:created_at].is_a?(String) &&
        value[:data].is_a?(Hash)
    end
    private_class_method :event?

    def blank_string?(value)
      !value.is_a?(String) || value.empty?
    end
    private_class_method :blank_string?
  end
end
