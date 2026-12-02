# frozen_string_literal: true

module Prontuno
  module Resources
    # `client.api_keys`: API keys. Requires a management key with `api_keys:*`.
    class ApiKeys < Base
      # The plaintext `key` is returned only once, so store it securely. Never retried
      # automatically.
      #
      # @example
      #   client.api_keys.create(name: "Production sender", type: "sending", domain_id: "dom_...")
      def create(params = {}, **kwargs)
        body, options = split_params(params, kwargs)
        post("api-keys", body, options: options)
      end

      # Includes revoked keys.
      def retrieve(api_key_id, **options)
        get("api-keys/#{id("API key", api_key_id)}", options: options)
      end

      # Permanently revokes the key. Requests using it fail immediately. Returns nil.
      def revoke(api_key_id, **options)
        delete_request("api-keys/#{id("API key", api_key_id)}", options: options)
      end

      # @param status [String, nil] "active" (the API's default), "revoked" or "all"
      # @param type [String, nil] "sending", "receiving", "mcp" or "management"
      def list(limit: nil, cursor: nil, status: nil, type: nil, **options)
        get("api-keys", query: { limit: limit, cursor: cursor, status: status, type: type }, options: options)
      end

      def list_all(limit: nil, cursor: nil, status: nil, type: nil, max_pages: nil, **options, &block)
        fetch = lambda do |page_cursor|
          list(limit: limit, cursor: page_cursor, status: status, type: type, **options)
        end
        paginate(max_pages, cursor, fetch, &block)
      end
    end
  end
end
