# frozen_string_literal: true

require "test_helper"
require "action_mailer"
require "open3"
require "rbconfig"

ActionMailer::Base.add_delivery_method :prontuno, Prontuno::Mailer

class TestMailer < ActionMailer::Base
  default from: "Acme <hello@mg.example.com>"
  self.delivery_method = :prontuno

  def welcome
    headers["X-Entity-Ref-ID"] = "order-1234"
    attachments["report.pdf"] = { mime_type: "application/pdf", content: "%PDF-1.7".b }
    attachments.inline["logo.png"] = "\x89PNG\r\n".b
    mail(to: "Ada <ada@example.com>", cc: "team@example.com", bcc: "audit@example.com",
         reply_to: "support@example.com", subject: "Welcome") do |format|
      format.text { render plain: "Welcome, Ada" }
      format.html { render html: "<p>Welcome, Ada</p>".html_safe }
    end
  end

  def plain
    mail(to: "ada@example.com", subject: "Plain", body: "Hi Ada")
  end
end

class MailerTest < Minitest::Test
  ACCEPTED = { emails: [{ id: "email_1", to: "ada@example.com", status: "queued" }] }.freeze

  def setup
    @client, @transport, = build_client(->(*) { json_response(ACCEPTED, status: 202) },
                                        api_key: nil, sending_key: "pno_send")
    TestMailer.prontuno_settings = { client: @client }
  end

  def encoded(bytes)
    [bytes].pack("m0")
  end

  def test_delivers_an_action_mailer_message
    message = TestMailer.welcome.deliver_now

    assert_equal ["POST #{BASE}/emails"], @transport.lines
    assert_equal "Bearer pno_send", @transport.header(0, "Authorization")
    refute_nil @transport.header(0, "Idempotency-Key")

    body = @transport.bodies.first
    attachments = body.delete("attachments").to_h { |attachment| [attachment["filename"], attachment] }

    assert_equal({ "from" => "Acme <hello@mg.example.com>", "to" => ["Ada <ada@example.com>"],
                   "cc" => ["team@example.com"], "bcc" => ["audit@example.com"],
                   "reply_to" => "support@example.com", "subject" => "Welcome",
                   "text" => "Welcome, Ada", "html" => "<p>Welcome, Ada</p>",
                   "headers" => { "X-Entity-Ref-ID" => "order-1234" } }, body)
    assert_equal({ "filename" => "report.pdf", "content" => encoded("%PDF-1.7"),
                   "content_type" => "application/pdf", "encoding" => "base64" }, attachments["report.pdf"])

    logo = attachments["logo.png"]

    assert_equal ["logo.png", encoded("\x89PNG\r\n".b), "image/png", "base64"],
                 logo.values_at("filename", "content", "content_type", "encoding")
    assert_equal message.attachments["logo.png"].content_id.delete("<>"), logo["content_id"]
    assert_equal ACCEPTED, message.prontuno_response
  end

  def test_delivers_a_plain_text_message
    TestMailer.plain.deliver_now

    assert_equal({ "from" => "Acme <hello@mg.example.com>", "to" => ["ada@example.com"],
                   "subject" => "Plain", "text" => "Hi Ada" }, @transport.bodies.first)
  end

  def test_delivers_with_the_mail_gem_alone
    message = Mail.new do
      from "hello@mg.example.com"
      to "ada@example.com"
      subject "Hi"
      content_type "text/html; charset=UTF-8"
      body "<p>Olá</p>"
    end
    message.delivery_method Prontuno::Mailer, client: @client

    message.deliver!

    assert_equal ACCEPTED, message.prontuno_response
    assert_equal "<p>Olá</p>", @transport.bodies.first["html"]
  end

  def test_builds_a_client_from_settings
    with_env("PRONTUNO_API_KEY", "pno_env") do
      mailer = Prontuno::Mailer.new("timeout" => 5, transport: @transport)
      mailer.deliver!(TestMailer.plain.message)

      assert_equal "Bearer pno_env", @transport.header(0, "Authorization")
      assert_match %r{\Aprontuno-ruby/\S+ actionmailer/#{Regexp.escape(ActionMailer.version.to_s)}\z},
                   @transport.header(0, "User-Agent")
    end

    Prontuno::Mailer.new(api_key: "pno_setting", app_info: "my-app/1.0", transport: @transport)
                    .deliver!(TestMailer.plain.message)

    assert_equal "Bearer pno_setting", @transport.header(1, "Authorization")
    assert_match %r{ my-app/1\.0\z}, @transport.header(1, "User-Agent")
  end

  def test_raises_without_an_api_key
    with_env("PRONTUNO_API_KEY", nil) do
      assert_raises(Prontuno::ConfigError) { Prontuno::Mailer.new.deliver!(TestMailer.plain.message) }
    end
  end

  def test_raises_api_errors
    client, = build_client(->(*) { error_response(422, "validation_error") })
    TestMailer.prontuno_settings = { client: client }

    assert_raises(Prontuno::ApiError) { TestMailer.plain.deliver_now }
  end

  def test_rejects_unsupported_messages
    {
      Mail.new(from: "a@x.com", bcc: "b@x.com", subject: "Hi", body: "Hi") => /at least one 'to'/,
      Mail.new(from: "a@x.com, b@x.com", to: "c@x.com", subject: "Hi", body: "Hi") => /one 'from'/,
      Mail.new(from: "a@x.com", to: "c@x.com", reply_to: "d@x.com, e@x.com", subject: "Hi",
               body: "Hi") => /one reply-to/
    }.each do |message, error|
      assert_raises(Prontuno::Mailer::UnsupportedMessageError) { Prontuno::Mailer.build_email(message) }
        .then { |raised| assert_match error, raised.message }
    end
  end

  def test_rejects_a_multipart_message_without_a_text_or_html_body
    message = Mail.new(from: "a@x.com", to: "b@x.com", subject: "Invite")
    message.add_part(Mail::Part.new(content_type: "text/calendar", body: "BEGIN:VCALENDAR"))
    message.add_part(Mail::Part.new(content_type: "application/json", body: "{}"))

    error = assert_raises(Prontuno::Mailer::UnsupportedMessageError) { Prontuno::Mailer.build_email(message) }
    assert_match(%r{text/plain and text/html}, error.message)
  end

  def test_skips_an_empty_body_and_defaults_the_attachment_type
    message = Mail.new(from: "a@x.com", to: "b@x.com", subject: "Files")
    message.attachments["data"] = { content: "raw".b, mime_type: nil }

    email = Prontuno::Mailer.build_email(message)

    refute email.key?(:text)
    assert_equal "raw", email[:attachments].first[:content]
    assert_kind_of String, email[:attachments].first[:content_type]
  end

  def test_registers_the_delivery_method_in_a_rails_app
    script = <<~RUBY
      require "rails"
      require "action_mailer/railtie"
      require "prontuno"

      class App < Rails::Application
        config.eager_load = false
        config.logger = Logger.new(nil)
        config.secret_key_base = "x" * 64
        config.action_mailer.delivery_method = :prontuno
        config.action_mailer.prontuno_settings = { api_key: "pno_app" }
      end
      App.initialize!

      print ActionMailer::Base.delivery_methods[:prontuno], " ", ActionMailer::Base.prontuno_settings
    RUBY
    output, status = Open3.capture2e(RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-e", script)

    assert_predicate status, :success?, output
    assert_equal format("Prontuno::Mailer %s", { api_key: "pno_app" }), output.lines.last
  end
end
