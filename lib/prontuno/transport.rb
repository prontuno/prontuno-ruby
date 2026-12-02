# frozen_string_literal: true

require "net/http"
require "openssl"
require "uri"

module Prontuno
  # The HTTP layer the client talks to. Any object that responds to `call(request)` and
  # returns a {Transport::Response} can be passed as the client's `transport:` option.
  #
  # A transport should raise {Prontuno::TimeoutError} (or any `Timeout::Error`) when the
  # attempt exceeds `request.timeout` seconds, and may raise {Prontuno::ResponseSizeError}
  # when the body exceeds `request.max_response_size` bytes. Other exceptions are reported
  # as {Prontuno::ConnectionError}. The client also enforces the size limit on the body it
  # receives.
  module Transport
    # @!attribute http_method [String] "GET", "POST", "PATCH" or "DELETE"
    # @!attribute url [String]
    # @!attribute headers [Hash{String=>String}]
    # @!attribute body [String, nil] the JSON request body
    # @!attribute timeout [Numeric] seconds allowed for this attempt
    # @!attribute max_response_size [Integer] bytes
    Request = Struct.new(:http_method, :url, :headers, :body, :timeout, :max_response_size, keyword_init: true)

    # @!attribute status [Integer]
    # @!attribute headers [Hash] header names in any case; values are Strings or Arrays
    # @!attribute body [String, #each, nil] the raw body, or an object yielding String chunks
    Response = Struct.new(:status, :headers, :body, keyword_init: true)

    # The default transport, built on Net::HTTP. It opens a new connection per attempt.
    class NetHttp
      METHODS = {
        "GET" => Net::HTTP::Get,
        "POST" => Net::HTTP::Post,
        "PATCH" => Net::HTTP::Patch,
        "DELETE" => Net::HTTP::Delete
      }.freeze

      def call(request)
        uri = URI.parse(request.url)
        deadline = monotonic_now + request.timeout
        http = build_http(uri, request.timeout)
        net_request = METHODS.fetch(request.http_method).new(uri.request_uri, request.headers)
        net_request.body = request.body if request.body

        http.start do
          http.request(net_request) do |net_response|
            return read_response(net_response, request, deadline)
          end
        end
      end

      private

      def build_http(uri, timeout)
        http = Net::HTTP.new(uri.hostname, uri.port)
        http.use_ssl = uri.scheme == "https"
        http.open_timeout = timeout
        http.read_timeout = timeout
        http.write_timeout = timeout
        http.ssl_timeout = timeout if http.use_ssl?
        http
      end

      def read_response(net_response, request, deadline)
        limit = request.max_response_size
        declared = Util.integer_header(net_response["content-length"])
        raise ResponseSizeError, limit if declared && declared > limit

        body = +""
        body.force_encoding(Encoding::BINARY)
        net_response.read_body do |chunk|
          raise TimeoutError, request.timeout if monotonic_now > deadline

          body << chunk
          raise ResponseSizeError, limit if body.bytesize > limit
        end

        Response.new(status: net_response.code.to_i, headers: net_response.to_hash, body: body)
      end

      def monotonic_now
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end
    end
  end
end
