# frozen_string_literal: true

module Prontuno
  module Resources
    # `client.smtp_credentials`: SMTP logins for one sending domain.
    class SmtpCredentials < Base
      # The `password` is returned only once, so store it securely. Never retried
      # automatically.
      #
      # @example
      #   client.smtp_credentials.create(name: "Legacy CRM", domain_id: "dom_...")
      def create(params = {}, **kwargs)
        body, options = split_params(params, kwargs)
        post("smtp-credentials", body, options: options)
      end

      def retrieve(smtp_credential_id, **options)
        get("smtp-credentials/#{id("SMTP credential", smtp_credential_id)}", options: options)
      end

      # Permanently revokes the credential. SMTP logins using it fail immediately. Returns nil.
      def revoke(smtp_credential_id, **options)
        delete_request("smtp-credentials/#{id("SMTP credential", smtp_credential_id)}", options: options)
      end

      # Replaces the password. The old password stops working immediately. Never retried
      # automatically.
      def reset_password(smtp_credential_id, **options)
        post("smtp-credentials/#{id("SMTP credential", smtp_credential_id)}/reset-password", options: options)
      end

      # @param status [String, nil] "active" (the API's default), "revoked" or "all"
      def list(limit: nil, cursor: nil, status: nil, **options)
        get("smtp-credentials", query: { limit: limit, cursor: cursor, status: status }, options: options)
      end

      def list_all(limit: nil, cursor: nil, status: nil, max_pages: nil, **options, &block)
        fetch = ->(page_cursor) { list(limit: limit, cursor: page_cursor, status: status, **options) }
        paginate(max_pages, cursor, fetch, &block)
      end
    end
  end
end
