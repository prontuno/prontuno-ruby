# frozen_string_literal: true

module Prontuno
  module Resources
    # `client.emails`: send email and read what was sent.
    class Emails < Base
      # @return [SentEmailAttachments]
      attr_reader :attachments

      def initialize(http)
        super
        @attachments = SentEmailAttachments.new(http)
      end

      # Sends one email. Uses the sending key.
      #
      # @param email [Hash] `from`, `to`, `subject`, and `text` and/or `html`; optionally `cc`,
      #   `bcc`, `reply_to`, `headers` and `attachments`. Symbol or String keys.
      # @param options [Hash] `idempotency_key:`, `timeout:`, `max_retries:`,
      #   `max_response_size:`, `headers:`
      # @return [Hash] `{ emails: [...] }`
      def send(email = nil, **options)
        require_email_hash(email, "send")
        post("emails", normalize_email(email), options: options, sending: true,
                                               allowed: HttpClient::IDEMPOTENT_REQUEST_OPTIONS)
      end

      # Sends up to 1,000 separate emails in one request. If any item is invalid, nothing is
      # sent. Uses the sending key.
      #
      # @param emails [Array<Hash>]
      # @return [Hash] `{ emails: [[...], ...] }`
      def send_batch(emails = nil, **options)
        require_email_hash({}, "send_batch") if emails.nil?
        raise ArgumentError, "emails must be an Array" unless emails.is_a?(Array)

        post("emails/batch", { emails: emails.map { |email| normalize_email(email) } },
             options: options, sending: true, allowed: HttpClient::IDEMPOTENT_REQUEST_OPTIONS)
      end

      # One email with its status, timestamps, stored text and HTML bodies, and attachments.
      def retrieve(email_id, **options)
        get("emails/#{id("email", email_id)}", options: options)
      end

      # One page of sent emails.
      # @return [Hash] `{ data: [...], pagination: { limit:, has_more:, next_cursor: } }`
      def list(limit: nil, cursor: nil, domain_id: nil, status: nil, **options)
        get("emails", query: { limit: limit, cursor: cursor, domain_id: domain_id, status: status },
                      options: options)
      end

      # Every sent email matching the filters, fetching pages as needed. Yields each email,
      # or returns an Enumerator without a block.
      def list_all(limit: nil, cursor: nil, domain_id: nil, status: nil, max_pages: nil, **options, &block)
        fetch = lambda do |page_cursor|
          list(limit: limit, cursor: page_cursor, domain_id: domain_id, status: status, **options)
        end
        paginate(max_pages, cursor, fetch, &block)
      end

      private

      # Without braces, Ruby passes `send(from: ..., to: ...)` as keyword arguments, which
      # are request options here (and `headers` is both an email field and an option).
      def require_email_hash(email, method)
        return unless email.nil?

        raise ArgumentError,
              "Pass the email as a Hash in braces, then any request options: " \
              "emails.#{method}({ from: ..., to: ... }, idempotency_key: ...)"
      end

      def normalize_email(email)
        raise ArgumentError, "email must be a Hash" unless email.is_a?(Hash)

        normalized = email.transform_keys(&:to_s)
        attachments = normalized["attachments"]
        return normalized if attachments.nil?
        raise ArgumentError, "attachments must be an Array" unless attachments.is_a?(Array)

        normalized.merge("attachments" => attachments.map { |attachment| normalize_attachment(attachment) })
      end

      # Binary Strings and IO objects are base64-encoded. Other Strings are sent as they are,
      # and the API reads them as base64 unless `encoding` says otherwise.
      def normalize_attachment(attachment)
        raise ArgumentError, "each attachment must be a Hash" unless attachment.is_a?(Hash)

        normalized = attachment.transform_keys(&:to_s)
        content = normalized["content"]
        bytes = if content.respond_to?(:read)
                  content.read.to_s.b
                elsif content.is_a?(String) && content.encoding == Encoding::BINARY
                  content
                end
        return normalized if bytes.nil?

        normalized.merge("content" => [bytes].pack("m0"), "encoding" => "base64")
      end
    end
  end
end
