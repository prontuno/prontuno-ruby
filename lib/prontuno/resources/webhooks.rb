# frozen_string_literal: true

module Prontuno
  module Resources
    # `client.webhooks`: webhook endpoints, plus signature verification helpers.
    class Webhooks < Base
      # The signing `secret` in the response is returned only once.
      #
      # @example
      #   client.webhooks.create(name: "Production", url: "https://example.com/hooks",
      #                          events: ["email.delivered"])
      def create(params = {}, **kwargs)
        body, options = split_params(params, kwargs)
        post("webhooks", body, options: options)
      end

      def retrieve(webhook_id, **options)
        get("webhooks/#{id("webhook", webhook_id)}", options: options)
      end

      # Never retried automatically. To switch between all domains and one domain, set
      # `is_global` too: `is_global: true, domain_id: nil` or `is_global: false, domain_id: "dom_..."`.
      def update(webhook_id, params = {}, **kwargs)
        path = "webhooks/#{id("webhook", webhook_id)}"
        body, options = split_params(params, kwargs)
        patch(path, body, options: options)
      end

      # Returns nil.
      def delete(webhook_id, **options)
        delete_request("webhooks/#{id("webhook", webhook_id)}", options: options)
      end

      # Replaces the signing secret. The previous secret stops working immediately.
      # @return [Hash] `{ id:, secret: }`
      def rotate_secret(webhook_id, **options)
        post("webhooks/#{id("webhook", webhook_id)}/rotate-secret", options: options)
      end

      def list(limit: nil, cursor: nil, **options)
        get("webhooks", query: { limit: limit, cursor: cursor }, options: options)
      end

      def list_all(limit: nil, cursor: nil, max_pages: nil, **options, &block)
        fetch = ->(page_cursor) { list(limit: limit, cursor: page_cursor, **options) }
        paginate(max_pages, cursor, fetch, &block)
      end

      # See {Prontuno::Webhook.verify_signature}.
      def verify_signature(payload, signature, secret, **options)
        Prontuno::Webhook.verify_signature(payload, signature, secret, **options)
      end

      # See {Prontuno::Webhook.construct_event}.
      def construct_event(payload, signature, secret, **options)
        Prontuno::Webhook.construct_event(payload, signature, secret, **options)
      end
    end
  end
end
