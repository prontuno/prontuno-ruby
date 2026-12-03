# frozen_string_literal: true

require_relative "prontuno/version"
require_relative "prontuno/errors"
require_relative "prontuno/util"
require_relative "prontuno/transport"
require_relative "prontuno/http_client"
require_relative "prontuno/pagination"
require_relative "prontuno/webhook"
require_relative "prontuno/resources/base"
require_relative "prontuno/resources/sent_email_attachments"
require_relative "prontuno/resources/emails"
require_relative "prontuno/resources/domains"
require_relative "prontuno/resources/suppressions"
require_relative "prontuno/resources/webhooks"
require_relative "prontuno/resources/api_keys"
require_relative "prontuno/resources/smtp_credentials"
require_relative "prontuno/resources/usage"
require_relative "prontuno/client"
require_relative "prontuno/mailer"
require_relative "prontuno/railtie" if defined?(Rails::Railtie)

# The official Ruby SDK for the Prontuno email API.
module Prontuno
end
