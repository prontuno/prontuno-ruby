# frozen_string_literal: true

require "json"
require "time"
require "uri"

module Prontuno
  # Sends requests to the Prontuno API: authentication, retries, and response parsing.
  # Use {Prontuno::Client} rather than this class directly.
  class HttpClient
    DEFAULT_BASE_URL = "https://api.prontuno.net/v1"
    DEFAULT_TIMEOUT = 30
    DEFAULT_MAX_RETRIES = 2
    DEFAULT_MAX_RESPONSE_SIZE = 10 * 1024 * 1024
    MAX_RETRY_DELAY = 60
    USER_AGENT = "prontuno-ruby/#{VERSION}".freeze
    LOOPBACK_HOSTS = %w[localhost 127.0.0.1 [::1]].freeze
    REQUEST_OPTIONS = %i[timeout max_retries max_response_size headers].freeze
    IDEMPOTENT_REQUEST_OPTIONS = (REQUEST_OPTIONS + %i[idempotency_key]).freeze
    NO_BODY = Object.new.freeze

    attr_reader :base_url, :timeout, :max_retries, :max_response_size, :user_agent, :transport
    attr_accessor :last_response

    def initialize(api_key: nil, sending_key: nil, management_key: nil, base_url: nil, timeout: nil,
                   max_retries: nil, max_response_size: nil, app_info: nil, transport: nil, sleeper: nil)
      shared_key = normalize_key(api_key)
      @sending_key = normalize_key(sending_key) || shared_key
      @management_key = normalize_key(management_key) || shared_key
      unless @sending_key || @management_key
        raise ConfigError, "A non-empty Prontuno API key is required (api_key, sending_key, or management_key)"
      end

      @timeout = validate_timeout(timeout.nil? ? DEFAULT_TIMEOUT : timeout)
      @max_retries = validate_max_retries(max_retries.nil? ? DEFAULT_MAX_RETRIES : max_retries)
      @max_response_size = validate_max_response_size(
        max_response_size.nil? ? DEFAULT_MAX_RESPONSE_SIZE : max_response_size
      )
      @base_url = normalize_base_url(base_url.nil? ? (base_url_from_env || DEFAULT_BASE_URL) : base_url)
      @user_agent = build_user_agent(app_info)
      @transport = transport || Transport::NetHttp.new
      raise ConfigError, "transport must respond to #call" unless @transport.respond_to?(:call)

      @sleeper = sleeper || ->(seconds) { Kernel.sleep(seconds) }
      raise ConfigError, "sleeper must respond to #call" unless @sleeper.respond_to?(:call)

      @last_response = nil
    end

    # @param method [String] "GET", "POST", "PATCH" or "DELETE"
    # @param path [String] relative to the base URL
    # @param body [Object] serialized as JSON when given
    # @param query [Hash] nil values are skipped
    # @param sending [Boolean] authenticate with the sending key instead of the management key
    # @param options [Hash] per-request options
    # @param allowed [Array<Symbol>] the option names this call accepts
    def request(method, path, body: NO_BODY, query: nil, sending: false, options: {}, allowed: REQUEST_OPTIONS)
      settings = request_settings(options, allowed)
      api_key = sending ? @sending_key : @management_key
      unless api_key
        role, option = sending ? %w[sending sending_key] : %w[management management_key]
        raise ConfigError,
              "#{method} /#{path} requires a #{role} API key; pass #{option} (or api_key) when creating the client"
      end

      headers = build_headers(settings[:headers], api_key)
      serialized = nil
      unless body.equal?(NO_BODY)
        set_header(headers, "Content-Type", "application/json")
        serialized = JSON.generate(body)
      end
      idempotency_key = settings[:idempotency_key]
      set_header(headers, "Idempotency-Key", idempotency_key) if idempotency_key

      transport_request = Transport::Request.new(
        http_method: method,
        url: build_url(path, query),
        headers: headers,
        body: serialized,
        timeout: settings[:timeout],
        max_response_size: settings[:max_response_size]
      )
      perform_with_retries(transport_request, settings[:max_retries], idempotency_key)
    end

    def inspect
      "#<#{self.class.name} base_url=#{@base_url.inspect}>"
    end

    private

    def perform_with_retries(request, max_retries, idempotency_key)
      safe_to_retry = %w[GET DELETE].include?(request.http_method) || !idempotency_key.nil?
      # Set once an attempt may have reached the API without a usable response, so a
      # retried DELETE that finds the resource already gone counts as success.
      may_have_applied = false
      attempt = 0

      loop do
        retry_allowed = safe_to_retry && attempt < max_retries
        begin
          status, headers, parsed = perform_attempt(request)
        rescue ResponseSizeError
          raise
        rescue StandardError => e
          raise connection_failure(e, request.timeout) unless retry_allowed

          may_have_applied = true
          pause(retry_delay(attempt))
          attempt += 1
          next
        end

        @last_response = Util.response_metadata(headers)
        return parsed if status.between?(200, 299)

        error = ApiError.new(status: status, body: normalize_error_body(parsed), headers: headers)
        return nil if may_have_applied && already_deleted?(request, error)
        raise error unless retry_allowed && retryable_response?(error)

        may_have_applied ||= error.status == 408 || error.status >= 500
        pause(retry_delay(attempt, headers))
        attempt += 1
      end
    end

    # One HTTP attempt. Returns [status, headers, parsed_body].
    def perform_attempt(request)
      response = @transport.call(request)
      status = Integer(response.status)
      headers = Util.normalize_headers(response.headers)
      return [status, headers, nil] if status == 204

      text = read_body(response.body, headers, request.max_response_size)
      [status, headers, parse_body(status, text)]
    end

    def connection_failure(error, timeout)
      case error
      when ConnectionError then error
      when ::Timeout::Error then TimeoutError.new(timeout)
      else ConnectionError.new("Could not connect to the Prontuno API: #{error.message}")
      end
    end

    def read_body(body, headers, limit)
      declared = Util.integer_header(headers["content-length"])
      raise ResponseSizeError, limit if declared && declared > limit

      text = +""
      text.force_encoding(Encoding::BINARY)
      if body.is_a?(String)
        text << body.b
        raise ResponseSizeError, limit if text.bytesize > limit
      elsif body
        body.each do |chunk|
          text << chunk.to_s.b
          raise ResponseSizeError, limit if text.bytesize > limit
        end
      end
      text.force_encoding(Encoding::UTF_8)
    end

    def parse_body(status, text)
      success = status >= 200 && status < 300
      if text.empty?
        raise ConnectionError, "Prontuno API returned an empty response" if success

        return nil
      end

      begin
        JSON.parse(text, symbolize_names: true)
      rescue JSON::ParserError, EncodingError
        raise ConnectionError, "Prontuno API returned invalid JSON" if success

        { error: { code: "invalid_response", message: text.scrub, retryable: false } }
      end
    end

    def normalize_error_body(value)
      value.is_a?(Hash) ? value : {}
    end

    # A DELETE retried after an attempt that may have succeeded finds the resource gone.
    def already_deleted?(request, error)
      return false unless request.http_method == "DELETE"

      error.status == 404 || (error.status == 409 && error.code == "already_revoked")
    end

    def retryable_response?(error)
      error.status == 408 ||
        error.status == 429 ||
        error.status >= 500 ||
        (error.status == 409 && error.code == "idempotency_request_in_progress")
    end

    def retry_delay(attempt, headers = nil)
      retry_after = headers && headers["retry-after"]
      if retry_after && !retry_after.strip.empty?
        seconds = Util.parse_float(retry_after)
        return [seconds, MAX_RETRY_DELAY].min if seconds && seconds >= 0

        date = parse_http_date(retry_after)
        return (date - Time.now).clamp(0, MAX_RETRY_DELAY) if date
      end

      [0.5 * (2**attempt), 5].min * (0.75 + (rand * 0.5))
    end

    def parse_http_date(value)
      Time.httpdate(value.strip)
    rescue ArgumentError
      begin
        Time.rfc2822(value.strip)
      rescue ArgumentError
        nil
      end
    end

    def pause(seconds)
      @sleeper.call(seconds)
    end

    def request_settings(options, allowed)
      unknown = options.keys - allowed
      raise ArgumentError, "Unknown request option(s): #{unknown.join(", ")}" unless unknown.empty?

      {
        timeout: options[:timeout].nil? ? @timeout : validate_timeout(options[:timeout]),
        max_retries: options[:max_retries].nil? ? @max_retries : validate_max_retries(options[:max_retries]),
        max_response_size: if options[:max_response_size].nil?
                             @max_response_size
                           else
                             validate_max_response_size(options[:max_response_size])
                           end,
        headers: validate_headers(options[:headers]),
        idempotency_key: validate_idempotency_key(options[:idempotency_key])
      }
    end

    def build_headers(extra, api_key)
      headers = {}
      extra.each { |name, value| headers[name.to_s] = value.to_s }
      set_header(headers, "Accept", "application/json")
      set_header(headers, "Authorization", "Bearer #{api_key}")
      set_header(headers, "User-Agent", @user_agent)
      headers
    end

    # Replaces any header with the same name, ignoring case.
    def set_header(headers, name, value)
      headers.delete_if { |key, _| key.casecmp?(name) }
      headers[name] = value
    end

    def build_url(path, query)
      url = "#{@base_url}/#{path.delete_prefix("/")}"
      pairs = (query || {}).compact.map { |key, value| [key.to_s, value.to_s] }
      pairs.empty? ? url : "#{url}?#{URI.encode_www_form(pairs)}"
    end

    def validate_timeout(value)
      unless value.is_a?(Numeric) && value.real? && value.to_f.finite? && value.positive?
        raise ConfigError, "timeout must be a positive number of seconds"
      end

      value
    end

    def validate_max_retries(value)
      raise ConfigError, "max_retries must be a non-negative Integer" unless value.is_a?(Integer) && value >= 0

      value
    end

    def validate_max_response_size(value)
      raise ConfigError, "max_response_size must be a positive Integer" unless value.is_a?(Integer) && value.positive?

      value
    end

    def validate_headers(value)
      return {} if value.nil?
      raise ConfigError, "headers must be a Hash" unless value.is_a?(Hash)

      value
    end

    def validate_idempotency_key(value)
      return nil if value.nil? || value == ""
      raise ConfigError, "idempotency_key must be a String" unless value.is_a?(String)

      value
    end

    def normalize_key(value)
      value.is_a?(String) && !value.strip.empty? ? value.strip : nil
    end

    def base_url_from_env
      value = ENV.fetch("PRONTUNO_BASE_URL", nil)&.strip
      value.nil? || value.empty? ? nil : value
    end

    # Require HTTPS so the API key is never sent in plain text. Plain HTTP is only
    # accepted for loopback hosts, whose traffic never leaves the machine.
    def normalize_base_url(value)
      uri = parse_absolute_url(value)
      scheme = uri.scheme.downcase
      if scheme == "http"
        unless LOOPBACK_HOSTS.include?(uri.host.downcase)
          raise ConfigError, "base_url must use https (plain http is only allowed for loopback hosts)"
        end
      elsif scheme != "https"
        raise ConfigError, "base_url must use https"
      end

      uri.scheme = scheme
      uri.host = uri.host.downcase
      uri.to_s.delete_suffix("/")
    end

    def parse_absolute_url(value)
      uri = URI.parse(value.to_s)
      raise ConfigError, "base_url must be a valid absolute URL" if uri.scheme.nil? || uri.host.nil? || uri.host.empty?

      uri
    rescue URI::InvalidURIError
      raise ConfigError, "base_url must be a valid absolute URL"
    end

    # The SDK's own identifier always comes first, so requests can be traced to an SDK version.
    def build_user_agent(app_info)
      return USER_AGENT if app_info.nil?
      if !app_info.is_a?(String) || app_info.match?(/[\x00-\x1f\x7f]/)
        raise ConfigError, "app_info must be a single-line String"
      end

      trimmed = app_info.strip
      trimmed.empty? ? USER_AGENT : "#{USER_AGENT} #{trimmed}"
    end
  end
end
