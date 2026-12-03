# frozen_string_literal: true

require_relative "lib/prontuno/version"

Gem::Specification.new do |spec|
  spec.name = "prontuno"
  spec.version = Prontuno::VERSION
  spec.authors = ["Prontuno Team"]
  spec.email = ["support@prontuno.com"]

  spec.summary = "Official Ruby SDK for the Prontuno email API"
  spec.description = "Send transactional email and manage domains, suppressions, webhooks, " \
                     "API keys and SMTP credentials with the Prontuno API, verify signed webhook events, " \
                     "and deliver Action Mailer email through Prontuno."
  spec.homepage = "https://github.com/prontuno/prontuno-ruby"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.1"

  spec.metadata = {
    "source_code_uri" => spec.homepage,
    "bug_tracker_uri" => "#{spec.homepage}/issues",
    "documentation_uri" => "https://prontuno.com/api-reference/general/introduction/",
    "rubygems_mfa_required" => "true"
  }

  spec.files = Dir["lib/**/*.rb"] + %w[README.md LICENSE.md]
  spec.require_paths = ["lib"]
end
