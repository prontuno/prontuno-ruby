# frozen_string_literal: true

module Prontuno
  # Rate-limit values from the `RateLimit-*` response headers. Each is nil when absent.
  RateLimit = Struct.new(:limit, :remaining, :reset, keyword_init: true)

  # Metadata for the most recently completed response, available on `client.last_response`.
  ResponseMetadata = Struct.new(:request_id, :rate_limit, keyword_init: true)

  # Base class for every error raised by the SDK.
  class Error < StandardError; end

  # Invalid client configuration or arguments, raised before any request is made.
  class ConfigError < Error; end

  # The API answered with a non-2xx status.
  class ApiError < Error
    attr_reader :status, :code, :request_id, :suggested_action, :details, :body, :headers,
                :retry_after, :rate_limit

    # @param status [Integer]
    # @param body [Hash] the parsed error body (symbol keys)
    # @param headers [Hash{String=>String}] response headers with lowercase names
    def initialize(status:, body:, headers:)
      primary = primary_error(status, body)
      super(primary[:message])
      @status = status
      @code = primary[:code]
      @request_id = headers["x-request-id"]
      @retryable = primary[:retryable].nil? ? status >= 500 : primary[:retryable] == true
      @suggested_action = primary[:suggested_action]
      @details = body[:errors]
      @body = body
      @headers = headers
      @retry_after = Util.integer_header(headers["retry-after"])
      @rate_limit = RateLimit.new(
        limit: Util.integer_header(headers["ratelimit-limit"]),
        remaining: Util.integer_header(headers["ratelimit-remaining"]),
        reset: Util.integer_header(headers["ratelimit-reset"])
      )
    end

    def retryable?
      @retryable
    end
    alias retryable retryable?

    private

    def primary_error(status, body)
      fallback = "Prontuno API request failed with status #{status}"
      error = body[:error]
      return { code: "api_error", message: fallback, retryable: status >= 500 } unless error.is_a?(Hash)

      code = error[:code].is_a?(String) ? error[:code] : "api_error"
      message = error[:message].is_a?(String) ? error[:message] : fallback
      error.merge(code: code, message: message)
    end
  end

  # The request could not be completed: a network failure, an unusable response, or
  # inconsistent pagination.
  class ConnectionError < Error
    def initialize(message = "Could not connect to the Prontuno API")
      super
    end
  end

  # One attempt took longer than the configured timeout.
  class TimeoutError < ConnectionError
    # @return [Numeric] the per-attempt timeout in seconds
    attr_reader :timeout

    def initialize(timeout)
      @timeout = timeout
      super("Prontuno API request timed out after #{timeout}s")
    end
  end

  # The response was larger than `max_response_size`. Never retried.
  class ResponseSizeError < ConnectionError
    def initialize(max_response_size)
      super("Prontuno API response exceeded the maximum size of #{max_response_size} bytes")
    end
  end

  # A webhook's `Prontuno-Signature` header is missing, malformed, stale, or doesn't match.
  class WebhookSignatureVerificationError < Error; end

  # A verified webhook payload isn't valid JSON or doesn't match the event schema.
  class WebhookPayloadError < Error; end
end
