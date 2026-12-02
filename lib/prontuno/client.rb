# frozen_string_literal: true

module Prontuno
  # The Prontuno API client.
  #
  # @example One key for everything
  #   client = Prontuno::Client.new(ENV.fetch("PRONTUNO_API_KEY"))
  #
  # @example Separate sending and management keys
  #   client = Prontuno::Client.new(
  #     sending_key: ENV["PRONTUNO_SENDING_KEY"],       # emails.send and emails.send_batch
  #     management_key: ENV["PRONTUNO_MANAGEMENT_KEY"]  # everything else
  #   )
  class Client
    attr_reader :emails, :domains, :suppressions, :webhooks, :api_keys, :smtp_credentials, :usage

    # @param api_key [String, nil] one key for every request; `sending_key` and
    #   `management_key` take precedence over it. May also be passed as `api_key:`.
    # @param options [Hash] `api_key:`, `sending_key:`, `management_key:`, `base_url:`,
    #   `timeout:` (seconds), `max_retries:`, `max_response_size:` (bytes), `app_info:`,
    #   `transport:`, `sleeper:`
    def initialize(api_key = nil, **options)
      unless api_key.nil?
        raise ConfigError, "Pass the API key positionally or as api_key:, not both" if options.key?(:api_key)

        options = options.merge(api_key: api_key)
      end
      @options = options.freeze
      @http = HttpClient.new(**options)
      @emails = Resources::Emails.new(@http)
      @domains = Resources::Domains.new(@http)
      @suppressions = Resources::Suppressions.new(@http)
      @webhooks = Resources::Webhooks.new(@http)
      @api_keys = Resources::ApiKeys.new(@http)
      @smtp_credentials = Resources::SmtpCredentials.new(@http)
      @usage = Resources::Usage.new(@http)
    end

    # Returns a client that sends with a different domain's sending key, keeping every other
    # setting, including the management key.
    def with_sending_key(sending_key)
      if !sending_key.is_a?(String) || sending_key.strip.empty?
        raise ConfigError, "with_sending_key requires a non-empty sending key"
      end

      self.class.new(**@options, sending_key: sending_key)
    end

    # Metadata for the most recently completed response, or nil before the first one.
    # @return [ResponseMetadata, nil]
    def last_response
      @http.last_response
    end

    # @return [String]
    def base_url
      @http.base_url
    end

    def inspect
      "#<#{self.class.name} base_url=#{base_url.inspect}>"
    end
  end
end
