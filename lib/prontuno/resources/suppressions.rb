# frozen_string_literal: true

module Prontuno
  module Resources
    # `client.suppressions`: addresses Prontuno won't send to.
    class Suppressions < Base
      # @example
      #   client.suppressions.create(email: "user@example.com")
      def create(params = {}, **kwargs)
        body, options = split_params(params, kwargs)
        post("suppressions", body, options: options)
      end

      # @param id_or_email [String] a suppression ID or an email address
      def retrieve(id_or_email, **options)
        get("suppressions/#{id("suppression", id_or_email)}", options: options)
      end

      # Only manual suppressions can be deleted. Returns nil.
      def delete(id_or_email, **options)
        delete_request("suppressions/#{id("suppression", id_or_email)}", options: options)
      end

      def list(limit: nil, cursor: nil, email: nil, **options)
        get("suppressions", query: { limit: limit, cursor: cursor, email: email }, options: options)
      end

      def list_all(limit: nil, cursor: nil, email: nil, max_pages: nil, **options, &block)
        fetch = ->(page_cursor) { list(limit: limit, cursor: page_cursor, email: email, **options) }
        paginate(max_pages, cursor, fetch, &block)
      end
    end
  end
end
