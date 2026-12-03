# frozen_string_literal: true

require "securerandom"

module Prontuno
  # A delivery method for the `mail` gem, and so for Action Mailer, that sends each message
  # through the Prontuno API.
  #
  # In Rails, the gem registers it as `:prontuno`:
  #
  #   config.action_mailer.delivery_method = :prontuno
  #   config.action_mailer.prontuno_settings = { api_key: ENV["PRONTUNO_SENDING_KEY"] }
  #
  # Without Rails, set it on a message or globally:
  #
  #   Mail.defaults { delivery_method Prontuno::Mailer, api_key: ENV["PRONTUNO_SENDING_KEY"] }
  #
  # Settings: `api_key:` (a sending key; defaults to `ENV["PRONTUNO_API_KEY"]`), `base_url:`,
  # `timeout:`, `max_retries:`, and `client:` to send with a `Prontuno::Client` you built
  # yourself. Each message gets a fresh idempotency key, so the SDK can safely retry it after a
  # timeout or a 5xx without sending it twice.
  class Mailer
    # A message uses something the Prontuno API can't send. Retrying won't help.
    class UnsupportedMessageError < Error; end

    CLIENT_SETTINGS = %i[api_key base_url timeout max_retries max_response_size app_info transport sleeper].freeze

    # Headers the API builds itself from the email's fields, or that describe the MIME
    # structure the API builds. Every other header is passed through.
    SKIPPED_HEADERS = %w[
      from to cc bcc reply-to subject date message-id mime-version content-type
      content-transfer-encoding content-disposition content-id return-path
    ].freeze

    attr_accessor :settings

    def initialize(settings = {})
      @settings = settings.to_h.transform_keys(&:to_sym)
    end

    # Sends the message. Returns the API's response, `{ emails: [...] }`, which is also
    # available afterwards as `message.prontuno_response`.
    def deliver!(message)
      response = client.emails.send(self.class.build_email(message), idempotency_key: SecureRandom.uuid)
      message.define_singleton_method(:prontuno_response) { response }
      response
    end

    # Converts a `Mail::Message` into a Prontuno send request.
    #
    # @raise [UnsupportedMessageError] the message has no `to` recipient, more than one
    #   `from` or `reply_to` address, or a multipart body Prontuno can't represent
    def self.build_email(message)
      email = addresses(message)
      email[:subject] = message.subject.to_s
      email.merge!(bodies(message))
      headers = custom_headers(message)
      email[:headers] = headers unless headers.empty?
      attachments = message.attachments.map { |part| attachment(part) }
      email[:attachments] = attachments unless attachments.empty?
      email
    end

    class << self
      private

      def addresses(message)
        to = formatted(message, :to)
        if to.empty?
          raise UnsupportedMessageError, "Prontuno needs at least one 'to' recipient; cc and bcc alone aren't enough"
        end

        from = formatted(message, :from)
        raise UnsupportedMessageError, "Prontuno supports only one 'from' address" if from.length > 1

        reply_to = formatted(message, :reply_to)
        raise UnsupportedMessageError, "Prontuno supports only one reply-to address" if reply_to.length > 1

        email = { from: from.first, to: to }
        cc = formatted(message, :cc)
        bcc = formatted(message, :bcc)
        email[:cc] = cc unless cc.empty?
        email[:bcc] = bcc unless bcc.empty?
        email[:reply_to] = reply_to.first unless reply_to.empty?
        email
      end

      # Addresses with their display names, such as "Ada <ada@example.com>".
      def formatted(message, field)
        header = message[field]
        header.nil? ? [] : Array(header.formatted)
      end

      def bodies(message)
        if message.multipart?
          text = message.text_part
          html = message.html_part
          if text.nil? && html.nil? && message.parts.any? { |part| !part.attachment? }
            raise UnsupportedMessageError, "Prontuno supports only text/plain and text/html bodies"
          end

          { text: text&.decoded, html: html&.decoded }.compact
        elsif message.mime_type == "text/html"
          { html: message.decoded }
        else
          { text: message.body.empty? ? nil : message.decoded }.compact
        end
      end

      def custom_headers(message)
        message.header.fields.each_with_object({}) do |field, headers|
          next if SKIPPED_HEADERS.include?(field.name.downcase)

          headers[field.name] = field.decoded.to_s
        end
      end

      def attachment(part)
        attachment = {
          filename: part.filename,
          content: part.decoded.b,
          content_type: part.mime_type || "application/octet-stream"
        }
        attachment[:content_id] = part.content_id.to_s.delete("<>") if part.inline? && part.content_id
        attachment
      end
    end

    private

    def client
      @client ||= @settings[:client] || Client.new(**client_options)
    end

    def client_options
      options = @settings.slice(*CLIENT_SETTINGS)
      options[:api_key] ||= ENV.fetch("PRONTUNO_API_KEY", nil)
      options[:sending_key] = options.delete(:api_key)
      options[:app_info] ||= "actionmailer/#{ActionMailer.version}" if defined?(ActionMailer.version)
      options
    end
  end
end
