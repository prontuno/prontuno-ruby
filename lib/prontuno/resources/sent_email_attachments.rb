# frozen_string_literal: true

module Prontuno
  module Resources
    # `client.emails.attachments`: files attached to sent emails.
    class SentEmailAttachments < Base
      # One page of a sent email's attachments, each with a fresh one-hour `download_url`
      # (nil while the file hasn't finished uploading).
      def list(email_id, limit: nil, cursor: nil, **options)
        get("emails/#{id("email", email_id)}/attachments", query: { limit: limit, cursor: cursor }, options: options)
      end

      # Every attachment on a sent email, fetching pages as needed.
      def list_all(email_id, limit: nil, cursor: nil, max_pages: nil, **options, &block)
        id("email", email_id)
        fetch = ->(page_cursor) { list(email_id, limit: limit, cursor: page_cursor, **options) }
        paginate(max_pages, cursor, fetch, &block)
      end

      # Attachment metadata with a fresh signed `download_url` that expires after one hour.
      # Raises a 403 `attachment_unavailable` ApiError while the file hasn't finished uploading.
      def retrieve(email_id, attachment_id, **options)
        get("emails/#{id("email", email_id)}/attachments/#{id("attachment", attachment_id)}", options: options)
      end
    end
  end
end
