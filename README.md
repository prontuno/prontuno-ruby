# Prontuno Ruby SDK

Ruby client for the [Prontuno API](https://prontuno.com/api-reference/general/introduction/). It supports email delivery, sending domains, suppressions, webhook endpoints, API keys, SMTP credentials, usage, cursor pagination, and signed webhook events. It also includes an [Action Mailer delivery method](#rails-and-action-mailer) for Rails.

## Installation

Add the gem to your Gemfile:

```ruby
gem "prontuno"
```

Or install it directly:

```bash
gem install prontuno
```

Ruby 3.1 or newer is required. The SDK has no runtime dependencies: it uses Ruby's standard `net/http`, `json`, `openssl`, and `uri` libraries.

## Quick start

Prontuno has two kinds of API key: a **sending key**, which can only send email from one verified domain, and a **management key**, which can do everything else. Give the client both and it uses the right one for each call:

```ruby
require "prontuno"
require "securerandom"

prontuno = Prontuno::Client.new(
  sending_key: ENV["PRONTUNO_SENDING_KEY"],       # emails.send and emails.send_batch
  management_key: ENV["PRONTUNO_MANAGEMENT_KEY"]  # everything else
)

result = prontuno.emails.send(
  {
    from: "Acme <hello@mg.example.com>",
    to: "ada@example.com",
    subject: "Welcome to Acme",
    html: "<h1>Welcome!</h1>"
  },
  idempotency_key: SecureRandom.uuid
)

puts result[:emails]
```

Requests and responses use the API's snake_case field names, so they match the Prontuno API directly. Responses are Hashes with Symbol keys, for example `result[:emails][0][:id]`. Request fields can use Symbol or String keys.

Pass an email as a Hash in braces, then any request options as keywords. Without braces, Ruby treats the email's fields as keyword arguments, and the SDK raises an `ArgumentError` that says so.

## API keys and routing

| Method                                                         | Key used         |
| -------------------------------------------------------------- | ---------------- |
| `emails.send`, `emails.send_batch`                             | `sending_key`    |
| Everything else, including `emails.list` and `emails.retrieve` | `management_key` |

- **One key for everything:** `Prontuno::Client.new(api_key)` or `Prontuno::Client.new(api_key: api_key)` uses that key for every request, for example a send-only app with just a sending key. `sending_key` and `management_key` take precedence over `api_key`.
- **Missing keys fail early:** calling a method whose key isn't configured raises a `Prontuno::ConfigError` before any request is made. A send-only client calling `domains.list` gets "GET /domains requires a management API key; pass management_key (or api_key) when creating the client" instead of a `403` from the API.
- **Blank keys count as unset**, so an empty environment variable doesn't send an empty `Authorization` header.
- **Several sending domains:** each sending key belongs to one domain. Use `with_sending_key` to get a client for another domain that keeps all other settings, including the management key:

```ruby
billing = prontuno.with_sending_key(ENV["PRONTUNO_BILLING_SENDING_KEY"])
billing.emails.send({ from: "billing@billing.example.com", to: "ada@example.com", subject: "Invoice", text: "Hi" })
```

## Configuration

```ruby
prontuno = Prontuno::Client.new(
  sending_key: ENV["PRONTUNO_SENDING_KEY"],
  management_key: ENV["PRONTUNO_MANAGEMENT_KEY"],
  base_url: "https://api.prontuno.net/v1",
  timeout: 30,                        # seconds, per attempt
  max_retries: 2,
  max_response_size: 10 * 1024 * 1024, # bytes
  app_info: "my-app/1.2.0"
)
```

`app_info` identifies your application in Prontuno's logs. It's added after the SDK's own User-Agent, so requests are sent as `prontuno-ruby/0.2.0 my-app/1.2.0`. It must be a single line.

The base URL defaults to `https://api.prontuno.net/v1`. To point every client at a different endpoint without code changes, set `PRONTUNO_BASE_URL` in the environment; an explicit `base_url` option takes precedence, and a blank value falls back to the default.

Custom API endpoints must use HTTPS. Plain HTTP is only accepted for `localhost`, `127.0.0.1`, and `[::1]`.

GET and DELETE requests are retried for transient responses (`408`, `429`, and `5xx`), network errors, and timeouts. POST send requests are retried only when an `idempotency_key` is present, including while the API reports `409 idempotency_request_in_progress`; other POST and PATCH requests are never automatically retried. Retries back off exponentially from 0.5 seconds up to 5 seconds, with jitter. The timeout applies to each attempt, so waiting between retries doesn't count against it; `Retry-After` is honoured up to 60 seconds. If a DELETE is retried after an attempt whose outcome is unknown (a network error, timeout, `408`, or `5xx`) and the retry finds the resource already gone (`404`, or `409 already_revoked`), the call succeeds. Identifiers are checked before any request, so an empty ID raises a `Prontuno::ConfigError`. Responses are limited to 10 MiB by default; use `max_response_size` to choose a different positive byte limit.

The metadata for the most recently completed response is available on `prontuno.last_response`, including the request ID and rate-limit values:

```ruby
prontuno.last_response.request_id
prontuno.last_response.rate_limit # => #<struct Prontuno::RateLimit limit=100, remaining=99, reset=42>
```

A client is safe to share between threads, but `last_response` reflects whichever request finished last.

### Custom transports

The client sends requests with `Net::HTTP` by default, opening a new connection per attempt. To use another HTTP library, or to stub requests in your own tests, pass any object with a `call(request)` method that returns a `Prontuno::Transport::Response`:

```ruby
transport = lambda do |request|
  # request.http_method, request.url, request.headers, request.body,
  # request.timeout (seconds), request.max_response_size (bytes)
  Prontuno::Transport::Response.new(status: 200, headers: { "content-type" => "application/json" },
                                    body: '{"data":[],"pagination":{"limit":20,"has_more":false,"next_cursor":null}}')
end

prontuno = Prontuno::Client.new("test-key", transport: transport)
```

The client still applies retries, the response size limit, and error handling to the transport's responses. A transport should raise `Prontuno::TimeoutError` (or any `Timeout::Error`) when an attempt runs past `request.timeout`; other exceptions are reported as `Prontuno::ConnectionError`.

## Emails

### Send one email

```ruby
prontuno.emails.send(
  {
    from: "Acme <hello@mg.example.com>",
    to: ["ada@example.com", "grace@example.com"],
    cc: "team@example.com",
    reply_to: "support@example.com",
    subject: "Your report",
    text: "The report is attached.",
    headers: { "X-Entity-Ref-ID" => "report-123" },
    attachments: [
      {
        filename: "report.pdf",
        content: File.binread("report.pdf"),
        content_type: "application/pdf"
      }
    ]
  }
)
```

How attachment `content` is sent depends on what you pass:

| `content`                                                                      | Sent as                                                                      |
| ------------------------------------------------------------------------------ | ---------------------------------------------------------------------------- |
| A binary String (`Encoding::BINARY`, as returned by `File.binread` or `String#b`) | Base64-encoded by the SDK, with `encoding: "base64"`                          |
| An IO (`File.open("report.pdf", "rb")`, `StringIO`, anything with `read`)      | Read, then base64-encoded by the SDK, with `encoding: "base64"`               |
| Any other String                                                               | As it is. The API reads it as base64 unless you set `encoding`               |

So pass a base64 String as it is, and for plain text set `encoding: "utf8"`:

```ruby
{ filename: "notes.txt", content: "Hello!", encoding: "utf8" }
```

A UTF-8 String without `encoding` is **not** encoded for you, because the API expects it to already be base64. Read files with `File.binread` (or open them with `"rb"`) so their bytes are encoded rather than misread as text.

Every email needs a `text` body, an `html` body, or both. Each email can have up to 100 recipients across `to`, `cc`, and `bcc`, and must be 25 MB or less once encoded with its attachments (larger emails are rejected with `413 message_too_large`). A batch holds up to 1,000 emails; if any item is invalid, nothing is sent.

### Send a batch

```ruby
prontuno.emails.send_batch(
  [
    { from: "hello@mg.example.com", to: "ada@example.com", subject: "Hello", text: "Hi Ada" },
    { from: "hello@mg.example.com", to: "grace@example.com", subject: "Hello", text: "Hi Grace" }
  ],
  idempotency_key: SecureRandom.uuid
)
```

### Retrieve and list

```ruby
email = prontuno.emails.retrieve("email_01kx...")
puts email[:status], email[:text], email[:html] # bodies are nil when absent or unavailable

page = prontuno.emails.list(limit: 50, status: "delivered", domain_id: "dom_01kx...")
page[:data]       # => [{ id: "email_01kx...", status: "delivered", ... }, ...]
page[:pagination] # => { limit: 50, has_more: true, next_cursor: "..." }

prontuno.emails.list_all(status: "bounced").each do |email|
  puts email[:id], email[:rejection_reason]
end
```

`list_all` fetches pages as you iterate. With a block it yields every item; without one it returns an `Enumerator`, so `prontuno.domains.list_all.first(5)` only fetches the pages it needs, and `.lazy` gives a lazy chain. Each iteration starts again from the first page.

Automatic pagination rejects repeated cursors and inconsistent pagination metadata with a `Prontuno::ConnectionError`. It reads at most 1,000 pages by default; pass `max_pages:` to `list_all` to choose a different positive limit. Pass `cursor:` to resume from a cursor.

`retrieve` returns the full email, including its stored `text` and `html` bodies and its `attachments`. List results contain only the status and metadata, so call `retrieve` when you need the content.

### Attachments

Attachments on a sent email come with a short-lived signed `download_url` that is valid for one hour, until `expires_at`. Both are `nil` while a file hasn't finished uploading, and `emails.attachments.retrieve` raises a `403 attachment_unavailable` until it has.

```ruby
page = prontuno.emails.attachments.list("email_01kx...", limit: 20)

prontuno.emails.attachments.list_all("email_01kx...").each do |attachment|
  puts attachment[:filename], attachment[:size], attachment[:download_url]
end

# Fetch a fresh link for one attachment, then download it.
attachment = prontuno.emails.attachments.retrieve("email_01kx...", "att_01kx...")
if attachment[:download_url]
  file = Net::HTTP.get(URI(attachment[:download_url]))
end
```

Download links expire, so request a fresh one with `emails.attachments.retrieve` (or `emails.retrieve`) instead of storing them. Treat `download_url` as opaque: it may be served from Prontuno's CDN or directly from storage, so don't parse it or depend on its host or path. Fetch it directly, without your API key. The file downloads under its original filename. `content_disposition` (`inline` or `attachment`) describes how the file was attached to the email, not how the link is served. A temporary storage outage returns a retryable `503 storage_unavailable`, which the SDK retries automatically.

## Domains

Fields for `create` and `update` methods can be passed as keywords or as a Hash: `create(domain: "x")` and `create({ domain: "x" }, timeout: 5)` are equivalent apart from the timeout.

```ruby
domain = prontuno.domains.create(domain: "mg.example.com")
puts domain[:dns_records]

current = prontuno.domains.retrieve(domain[:id])
page = prontuno.domains.list(limit: 50)

prontuno.domains.list_all.each do |item|
  puts item[:domain], item[:is_verified]
end
```

## Suppressions

```ruby
suppression = prontuno.suppressions.create(email: "user@example.com")

prontuno.suppressions.retrieve(suppression[:id])
prontuno.suppressions.retrieve("user@example.com")
prontuno.suppressions.delete(suppression[:id])

prontuno.suppressions.list_all(email: "user@example.com").each do |item|
  puts item[:email], item[:type]
end
```

Only manual suppressions can be deleted through the API.

## Webhook endpoints

```ruby
webhook = prontuno.webhooks.create(
  name: "Production app",
  url: "https://example.com/webhooks/prontuno",
  events: ["email.delivered", "email.bounced", "email.complained"]
  # Omit domain_id for a team-wide webhook, or scope it to one verified domain:
  # domain_id: "dom_01kx..."
)

# The signing secret is returned only once. Store it securely.
puts webhook[:secret]

prontuno.webhooks.retrieve(webhook[:id])
prontuno.webhooks.update(webhook[:id], is_enabled: false)
# Switching scope needs is_global as well as domain_id:
prontuno.webhooks.update(webhook[:id], is_global: false, domain_id: "dom_01kx...")

secret = prontuno.webhooks.rotate_secret(webhook[:id])[:secret]

prontuno.webhooks.list_all.each do |item|
  puts item[:name], item[:events].inspect
end

prontuno.webhooks.delete(webhook[:id])
```

### Event types

| Event              | Sent when                                                                                                   |
| ------------------ | ----------------------------------------------------------------------------------------------------------- |
| `email.sent`       | Prontuno's outbound mail server accepted the email for delivery.                                            |
| `email.delivered`  | The recipient's mail server accepted the email.                                                             |
| `email.deferred`   | The recipient's mail server temporarily refused the email. Delivery is retried.                             |
| `email.bounced`    | The recipient's mail server permanently refused the email.                                                  |
| `email.expired`    | Delivery was retried until the retry period ran out without success.                                        |
| `email.rejected`   | Prontuno refused the email before sending it, for example because the recipient is on the suppression list. |
| `email.complained` | The recipient reported the email as spam to their mailbox provider.                                         |

Subscribe to any combination with `events`. Each event's `data` describes the email it relates to. The list is also available as `Prontuno::Webhook::EVENT_TYPES`.

Rotating a secret invalidates the previous one immediately, so update your receiver right away.

## API keys

Managing API keys requires a `management` API key.

```ruby
# Key permissions (scopes) come from its type and can't be chosen individually.
sending_key = prontuno.api_keys.create(
  name: "Production sender",
  type: "sending", # email:send from one verified domain
  domain_id: "dom_01kx..."
)

# The plaintext key is returned only once. Store it securely.
puts sending_key[:key]

prontuno.api_keys.create(name: "Support agent", type: "mcp")
prontuno.api_keys.create(name: "Agent that sends", type: "mcp", allow_email_sending: true, domain_id: "dom_01kx...")
prontuno.api_keys.create(name: "Ops automation", type: "management")

prontuno.api_keys.retrieve(sending_key[:id]) # includes revoked keys

prontuno.api_keys.list_all(status: "all", type: "sending").each do |key|
  puts key[:name], key[:status], key[:last_used_at]
end

# Requests using a revoked key fail immediately. Revoking twice raises 409 already_revoked.
prontuno.api_keys.revoke(sending_key[:id])
```

| Type         | Scopes                                                                                                                                                         |
| ------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `sending`    | `email:send` for one verified domain (`domain_id` required)                                                                                                    |
| `mcp`        | Account scopes such as `domains:*`, `emails:read`, `suppressions:*`, `usage:read`, and `webhooks:*`, plus `email:send` with `allow_email_sending: true` and a `domain_id` |
| `management` | The `mcp` account scopes without `email:send`, plus `api_keys:*` and `smtp_credentials:*`                                                                      |

`list` and `list_all` return active keys by default; pass `status: "revoked"` or `"all"` to include others.

## SMTP credentials

```ruby
credential = prontuno.smtp_credentials.create(name: "Legacy CRM", domain_id: "dom_01kx...")

# Use these as the SMTP login. The password is returned only once.
puts credential[:username], credential[:password]

password = prontuno.smtp_credentials.reset_password(credential[:id])[:password] # old password stops working

prontuno.smtp_credentials.retrieve(credential[:id])
prontuno.smtp_credentials.list_all(status: "all").each do |item|
  puts item[:username], item[:status]
end

prontuno.smtp_credentials.revoke(credential[:id]) # SMTP logins fail immediately
```

Creating API keys and SMTP credentials, and resetting passwords, are never retried automatically, so a timeout can't create a duplicate secret.

## Usage

```ruby
usage = prontuno.usage.retrieve

if usage.dig(:subscription, :is_active)
  puts usage[:subscription][:recipients_remaining] # nil on the unlimited plan
end
puts usage[:credits][:balance] # prepaid credits; one covers one recipient
puts usage[:limits][:domains]  # { used: 12, limit: 1000 }, limit is nil when unlimited
```

Sends draw on the subscription allowance first while it's active, then on prepaid credits. `subscription` is `nil` when the team has no plan, and `recipients_remaining` is `0` while the subscription isn't active.

## Errors

Every error the SDK raises inherits from `Prontuno::Error`.

```ruby
begin
  prontuno.emails.retrieve("email_missing")
rescue Prontuno::ApiError => e
  e.status           # 404
  e.code             # "not_found"
  e.message          # "Email not found"
  e.request_id       # x-request-id
  e.retryable?       # also available as e.retryable
  e.suggested_action # for example "fix_input" or "retry_later", or nil
  e.details          # validation/batch details, when present
  e.retry_after      # seconds, when the API sends Retry-After
  e.rate_limit       # #<struct Prontuno::RateLimit limit=..., remaining=..., reset=...>
  e.body             # the parsed error body
  e.headers          # response headers, with lowercase names
end
```

| Error                                         | Raised when                                                                                                     |
| --------------------------------------------- | --------------------------------------------------------------------------------------------------------------- |
| `Prontuno::ConfigError`                       | The client options or a method's arguments are invalid, or the needed API key is missing. Nothing was sent.    |
| `Prontuno::ApiError`                          | The API answered with a non-2xx status.                                                                         |
| `Prontuno::ConnectionError`                   | The request couldn't be completed: a network failure, an empty or invalid response, or inconsistent pagination. |
| `Prontuno::TimeoutError`                      | An attempt took longer than `timeout`. A subclass of `ConnectionError`.                                         |
| `Prontuno::ResponseSizeError`                 | The response was larger than `max_response_size`. A subclass of `ConnectionError`, never retried.              |
| `Prontuno::WebhookSignatureVerificationError` | A webhook signature is missing, malformed, stale, or doesn't match.                                             |
| `Prontuno::WebhookPayloadError`               | A verified webhook payload isn't a valid event.                                                                 |

## Rails and Action Mailer

The gem includes an Action Mailer delivery method, so your mailers, Devise emails, and anything else built on Action Mailer send through Prontuno. It's registered as `:prontuno` when the gem loads in a Rails app; there's nothing else to install.

```ruby
# config/environments/production.rb
config.action_mailer.delivery_method = :prontuno
config.action_mailer.prontuno_settings = {
  api_key: Rails.application.credentials.dig(:prontuno, :sending_key)
}
```

Then send email the usual Rails way:

```ruby
class ReportMailer < ApplicationMailer
  default from: "Acme <hello@mg.example.com>"

  def ready(user)
    headers["X-Entity-Ref-ID"] = "report-123"
    attachments["report.pdf"] = File.binread("report.pdf")
    attachments.inline["logo.png"] = File.binread("logo.png")
    mail(to: user.email, reply_to: "support@example.com", subject: "Your report")
  end
end

message = ReportMailer.ready(user).deliver_now
message.prontuno_response # => { emails: [{ id: "...", to: "...", status: "queued", ... }] }
```

Use a sending key bound to the domain you send from. `prontuno_settings` takes:

| Setting       | Description                                                                         |
| ------------- | ----------------------------------------------------------------------------------- |
| `api_key`     | Sending key. Defaults to `ENV["PRONTUNO_API_KEY"]`.                                 |
| `base_url`    | API endpoint. Defaults to `ENV["PRONTUNO_BASE_URL"]`, then the production API.      |
| `timeout`     | Seconds allowed for each attempt (default 30).                                      |
| `max_retries` | Retries for transient failures (default 2).                                         |
| `client`      | A `Prontuno::Client` to send with instead, for example one with custom settings.    |

Each message is sent in its own request with a fresh idempotency key, so a timeout or `5xx` is retried without sending the email twice. Text and HTML parts, `cc`, `bcc`, `reply_to`, custom headers, attachments, and inline attachments are supported. A message Prontuno can't send raises `Prontuno::Mailer::UnsupportedMessageError`: one with only `cc` or `bcc` recipients, more than one `from` or `reply_to` address, or no text or HTML part. Action Mailer's `raise_delivery_errors` setting decides whether delivery errors are raised.

Outside Rails, the same delivery method works with the [mail](https://github.com/mikel/mail) gem:

```ruby
Mail.defaults do
  delivery_method Prontuno::Mailer, api_key: ENV.fetch("PRONTUNO_SENDING_KEY")
end
```

## Webhooks

Prontuno signs the exact raw request body with HMAC-SHA256. Verify the raw body before parsing it, and don't parse and re-serialize it first.

```ruby
event = Prontuno::Webhook.construct_event(raw_body, signature_header, ENV.fetch("PRONTUNO_WEBHOOK_SIGNING_SECRET"))
```

`construct_event` verifies the signature, then returns the event as a Hash with Symbol keys. Event types added to Prontuno after this SDK version are returned as they are, so handle unknown `type` values with a default branch and acknowledge them.

### Rails

```ruby
class ProntunoWebhooksController < ActionController::API
  def create
    event = Prontuno::Webhook.construct_event(
      request.raw_post,
      request.headers["Prontuno-Signature"],
      Rails.application.credentials.prontuno_webhook_signing_secret
    )

    case event[:type]
    when "email.delivered"
      Rails.logger.info("Delivered #{event[:data][:email_id]} at #{event[:data][:delivered_at]}")
    when "email.bounced"
      Rails.logger.info("Bounced: #{event[:data][:reason]} (#{event[:data].dig(:bounce, :type)})")
    when "email.complained"
      Rails.logger.info("Recipient marked the email as spam: #{event[:data][:to_email]}")
    else
      # Event types added after this SDK version arrive here; acknowledge them.
    end

    head :no_content
  rescue Prontuno::WebhookSignatureVerificationError, Prontuno::WebhookPayloadError
    head :bad_request
  end
end
```

### Rack and Sinatra

```ruby
require "sinatra"
require "prontuno"

WEBHOOK_SECRET = ENV.fetch("PRONTUNO_WEBHOOK_SIGNING_SECRET")

post "/webhooks/prontuno" do
  event = Prontuno::Webhook.construct_event(
    request.body.read,
    request.env["HTTP_PRONTUNO_SIGNATURE"],
    WEBHOOK_SECRET
  )
  # Use event[:event_id] to make the handler idempotent.
  puts "#{event[:type]} #{event[:event_id]}"
  status 204
rescue Prontuno::WebhookSignatureVerificationError, Prontuno::WebhookPayloadError
  halt 400, "Invalid webhook"
end
```

In a plain Rack app, read the body from `env["rack.input"]` and the header from `env["HTTP_PRONTUNO_SIGNATURE"]`.

The default timestamp tolerance is five minutes. Pass `tolerance: 0` to skip the timestamp check. To verify without parsing, call `Prontuno::Webhook.verify_signature(raw_body, signature, secret)`, which returns `true` or raises. `prontuno.webhooks.verify_signature` and `prontuno.webhooks.construct_event` do the same. The webhook helpers don't need an API key. Signatures are compared in constant time, and a header with several `v1` signatures passes if any of them matches.

Webhook requests include these useful headers:

- `Prontuno-Event`
- `Prontuno-Event-Id`
- `Prontuno-Webhook-Id`
- `Prontuno-Signature` (`t=<unix-seconds>,v1=<hex-hmac>`)
- `Prontuno-Delivery-Attempt`
- `Idempotency-Key` (the event ID)

See [Event types](#event-types) for every event and when it's sent.

Respond with any `2xx` status after processing. Use the event ID to make your handler idempotent because deliveries can be retried.

## Request options

Every resource method accepts per-request options as keywords: a timeout, retry count, response size limit, and extra headers. `emails.send` and `emails.send_batch` also accept `idempotency_key:`.

```ruby
prontuno.emails.retrieve(
  "email_01kx...",
  timeout: 10,
  max_retries: 1,
  max_response_size: 2 * 1024 * 1024,
  headers: { "X-Correlation-Id" => "job_123" }
)
```

Extra headers can't replace the `Authorization`, `Accept`, or `User-Agent` headers the SDK sets. Unknown options raise an `ArgumentError`.

## Development

```bash
bundle install
bundle exec rake          # RuboCop and the test suite
bundle exec rake test     # tests only; they never use the network
```

## License

The Prontuno Ruby SDK is open-sourced software licensed under the [MIT license](LICENSE.md).
