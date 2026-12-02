# frozen_string_literal: true

unless ENV["COVERAGE"] == "false"
  require "simplecov"
  SimpleCov.start do
    add_filter "/test/"
    enable_coverage :branch
    minimum_coverage line: 99, branch: 95
  end
end

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)
require "prontuno"
require "minitest/autorun"
require "json"
require "openssl"
require "stringio"

# Tests expect the default endpoint unless they set this themselves.
ENV.delete("PRONTUNO_BASE_URL")

# A transport that records requests and answers from a block, without any network.
class FakeTransport
  attr_reader :requests

  def initialize(&responder)
    @responder = responder
    @requests = []
  end

  def call(request)
    @requests << request
    result = @responder.call(request, @requests.length)
    raise result if result.is_a?(Exception)

    result
  end

  def bodies
    @requests.map { |request| request.body && JSON.parse(request.body) }
  end

  def lines
    @requests.map { |request| "#{request.http_method} #{request.url}" }
  end

  def header(index, name)
    @requests[index].headers.find { |key, _| key.casecmp?(name) }&.last
  end
end

module TestHelpers
  BASE = "https://api.prontuno.net/v1"

  def json_response(body, status: 200, headers: {})
    Prontuno::Transport::Response.new(
      status: status,
      headers: { "Content-Type" => "application/json" }.merge(headers),
      body: JSON.generate(body)
    )
  end

  def raw_response(body, status: 200, headers: {})
    Prontuno::Transport::Response.new(status: status, headers: headers, body: body)
  end

  def no_content
    raw_response(nil, status: 204)
  end

  def error_response(status, code, message: "Failed", retryable: nil, headers: {})
    error = { code: code, message: message }
    error[:retryable] = retryable unless retryable.nil?
    json_response({ error: error }, status: status, headers: headers)
  end

  # Returns [client, transport, sleeps]. Without a responder, every request gets `{}`.
  def build_client(responder = nil, **options)
    responder ||= ->(*) { json_response({}) }
    transport = FakeTransport.new(&responder)
    sleeps = []
    options = { api_key: "test" }.merge(options)
    client = Prontuno::Client.new(transport: transport, sleeper: ->(seconds) { sleeps << seconds }, **options)
    [client, transport, sleeps]
  end

  # Responds with each value in turn; nil means 204 No Content.
  def sequence(*responses)
    queue = responses.dup
    lambda do |*|
      response = queue.shift
      response.nil? ? no_content : response
    end
  end

  def page(data, has_more: false, next_cursor: nil, limit: 1)
    json_response({ data: data, pagination: { limit: limit, has_more: has_more, next_cursor: next_cursor } })
  end

  def with_env(name, value)
    original = ENV.fetch(name, nil)
    value.nil? ? ENV.delete(name) : ENV[name] = value
    yield
  ensure
    original.nil? ? ENV.delete(name) : ENV[name] = original
  end

  EMAIL = { from: "a@example.com", to: "b@example.com", subject: "Hi", text: "Hi" }.freeze
end

module Minitest
  class Test
    include TestHelpers
  end
end
