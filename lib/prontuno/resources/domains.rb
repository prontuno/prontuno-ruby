# frozen_string_literal: true

module Prontuno
  module Resources
    # `client.domains`: sending domains.
    class Domains < Base
      # @example
      #   client.domains.create(domain: "mg.example.com")
      def create(params = {}, **kwargs)
        body, options = split_params(params, kwargs)
        post("domains", body, options: options)
      end

      def retrieve(domain_id, **options)
        get("domains/#{id("domain", domain_id)}", options: options)
      end

      def list(limit: nil, cursor: nil, **options)
        get("domains", query: { limit: limit, cursor: cursor }, options: options)
      end

      def list_all(limit: nil, cursor: nil, max_pages: nil, **options, &block)
        fetch = ->(page_cursor) { list(limit: limit, cursor: page_cursor, **options) }
        paginate(max_pages, cursor, fetch, &block)
      end
    end
  end
end
