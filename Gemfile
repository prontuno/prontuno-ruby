# frozen_string_literal: true

source "https://rubygems.org"

gemspec

gem "minitest", "~> 5.25"
gem "rake", "~> 13.2"
gem "rubocop", "~> 1.75", require: false
gem "rubocop-minitest", "~> 0.38", require: false
gem "simplecov", "~> 0.22", require: false

# The Action Mailer delivery method is tested against the Rails version in RAILS_VERSION,
# such as "7.2", or the newest one this Ruby supports.
rails_requirement = ENV.fetch("RAILS_VERSION", nil)&.then { |version| "~> #{version}.0" } || ">= 7.1"
gem "actionmailer", rails_requirement
gem "railties", rails_requirement

# Windows has no system time zone database, which Rails needs to boot in the Railtie test.
gem "tzinfo-data" if Gem.win_platform?
