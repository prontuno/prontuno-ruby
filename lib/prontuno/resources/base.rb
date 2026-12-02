# frozen_string_literal: true

module Prontuno
  module Resources
    # Shared behavior for API resources.
    class Base
      def initialize(http)
        @http = http
      end

      def inspect
        "#<#{self.class.name}>"
      end

      private

      def get(path, query: nil, options: {})
        @http.request("GET", path, query: query, options: options)
      end

      def post(path, body = HttpClient::NO_BODY, options: {}, sending: false, allowed: HttpClient::REQUEST_OPTIONS)
        @http.request("POST", path, body: body, sending: sending, options: options, allowed: allowed)
      end

      def patch(path, body, options: {})
        @http.request("PATCH", path, body: body, options: options)
      end

      def delete_request(path, options: {})
        @http.request("DELETE", path, options: options)
        nil
      end

      def id(label, value)
        Util.path_id(label, value)
      end

      # Splits keyword arguments into body fields and request options, and merges the
      # fields into `params`, so both `create(name: "x")` and `create({ name: "x" }, timeout: 5)`
      # work.
      def split_params(params, kwargs)
        raise ArgumentError, "params must be a Hash" unless params.is_a?(Hash)

        options = kwargs.slice(*HttpClient::REQUEST_OPTIONS)
        [params.merge(kwargs.except(*HttpClient::REQUEST_OPTIONS)), options]
      end

      # Yields every item to `each_item`, or returns an Enumerator that fetches pages as it's
      # iterated. `fetch_page` receives the cursor for each page and returns that page.
      def paginate(max_pages, cursor, fetch_page, &each_item)
        PaginationGuard.validate_max_pages(max_pages)
        enumerator = Enumerator.new do |yielder|
          guard = PaginationGuard.new(max_pages, cursor)
          next_cursor = cursor
          loop do
            page = fetch_page.call(next_cursor) || {}
            Array(page[:data]).each { |item| yielder << item }
            next_cursor = guard.next_cursor(page[:pagination])
            break unless next_cursor
          end
        end
        each_item ? enumerator.each(&each_item) : enumerator
      end
    end
  end
end
