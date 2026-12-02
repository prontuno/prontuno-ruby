# frozen_string_literal: true

module Prontuno
  # Stops automatic pagination from looping forever on inconsistent API responses.
  class PaginationGuard
    DEFAULT_MAX_PAGES = 1_000

    def self.validate_max_pages(max_pages)
      resolved = max_pages.nil? ? DEFAULT_MAX_PAGES : max_pages
      raise ConfigError, "max_pages must be a positive Integer" unless resolved.is_a?(Integer) && resolved.positive?

      resolved
    end

    def initialize(max_pages, initial_cursor)
      @max_pages = self.class.validate_max_pages(max_pages)
      @pages = 0
      @seen_cursors = {}
      @seen_cursors[initial_cursor] = true if cursor?(initial_cursor)
    end

    # Returns the cursor for the next page, or nil when there are no more pages.
    def next_cursor(pagination)
      @pages += 1
      pagination = {} unless pagination.is_a?(Hash)
      return nil unless pagination[:has_more]

      if @pages >= @max_pages
        raise ConnectionError, "Prontuno API pagination exceeded the maximum of #{@max_pages} pages"
      end

      cursor = pagination[:next_cursor]
      unless cursor?(cursor)
        raise ConnectionError,
              "Prontuno API pagination indicated more results without a next cursor"
      end
      raise ConnectionError, "Prontuno API returned a repeated pagination cursor" if @seen_cursors.key?(cursor)

      @seen_cursors[cursor] = true
      cursor
    end

    private

    def cursor?(value)
      value.is_a?(String) && !value.empty?
    end
  end
end
