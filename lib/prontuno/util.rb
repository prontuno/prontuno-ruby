# frozen_string_literal: true

module Prontuno
  # Internal helpers.
  module Util
    UNRESERVED = /[^A-Za-z0-9\-._~]/

    module_function

    # Encodes one identifier as a URL path segment, rejecting values that would change the path.
    def path_id(label, id)
      if !id.is_a?(String) || id.strip.empty? || id == "." || id == ".."
        raise ConfigError, "A #{label} identifier is required"
      end

      id.b.gsub(UNRESERVED) { |char| format("%%%02X", char.ord) }
    end

    # Parses a numeric header value, returning an Integer for whole numbers, or nil.
    def number_header(value)
      number = parse_float(value)
      return nil if number.nil?

      number == number.truncate ? number.to_i : number
    end

    # Parses a numeric header value truncated to an Integer, or nil.
    def integer_header(value)
      parse_float(value)&.truncate
    end

    def parse_float(value)
      return nil if value.nil?

      number = Float(value.to_s.strip, exception: false)
      number&.finite? ? number : nil
    end

    def response_metadata(headers)
      ResponseMetadata.new(
        request_id: headers["x-request-id"],
        rate_limit: RateLimit.new(
          limit: number_header(headers["ratelimit-limit"]),
          remaining: number_header(headers["ratelimit-remaining"]),
          reset: number_header(headers["ratelimit-reset"])
        )
      )
    end

    # Lowercases header names and joins repeated values.
    def normalize_headers(headers)
      (headers || {}).each_with_object({}) do |(name, value), normalized|
        key = name.to_s.downcase
        value = Array(value).join(", ")
        normalized[key] = normalized.key?(key) ? "#{normalized[key]}, #{value}" : value
      end
    end
  end
end
