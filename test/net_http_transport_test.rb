# frozen_string_literal: true

require "test_helper"
require "socket"

# Exercises the default Net::HTTP transport against a tiny HTTP server on the loopback
# interface, so no request leaves the machine.
class NetHttpTransportTest < Minitest::Test
  Received = Struct.new(:request_line, :headers, :body)

  def setup
    @server = TCPServer.new("127.0.0.1", 0)
    @port = @server.addr[1]
    @received = Queue.new
    @threads = []
  end

  def teardown
    @server.close unless @server.closed?
    @threads.each { |thread| thread.kill.join(1) }
  end

  # Answers each connection with `respond.call(socket, received)`.
  def serve(&respond)
    @threads << Thread.new do
      loop do
        socket = @server.accept
        begin
          received = read_request(socket)
          @received << received
          respond.call(socket, received)
        rescue Errno::ECONNRESET, Errno::EPIPE
          # The client hung up first, for example after rejecting an oversized body.
          nil
        ensure
          socket.close unless socket.closed?
        end
      end
    rescue IOError, Errno::EBADF
      nil
    end
  end

  def read_request(socket)
    request_line = socket.gets.to_s.chomp
    headers = {}
    while (line = socket.gets) && line != "\r\n"
      name, value = line.chomp.split(": ", 2)
      headers[name.downcase] = value
    end
    length = headers["content-length"].to_i
    Received.new(request_line, headers, length.positive? ? socket.read(length) : nil)
  end

  def write_response(socket, status, body, headers = {})
    head = ["HTTP/1.1 #{status} Status", "Connection: close"]
    unless headers.key?("Content-Length") || headers.key?("Transfer-Encoding")
      head << "Content-Length: #{body.bytesize}"
    end
    headers.each { |name, value| head << "#{name}: #{value}" }
    socket.write("#{head.join("\r\n")}\r\n\r\n#{body}")
  end

  def client(**options)
    Prontuno::Client.new("pno_test", base_url: "http://127.0.0.1:#{@port}/v1", sleeper: ->(_) {}, **options)
  end

  def test_round_trips_a_request
    serve do |socket, _|
      write_response(socket, 202, '{"emails":[{"id":"email_1"}]}', "X-Request-Id" => "req_1",
                                                                   "Content-Type" => "application/json")
    end

    result = client(app_info: "test-app/1.0").emails.send(EMAIL, idempotency_key: "key-1",
                                                                 headers: { "X-Trace" => "t1" })

    assert_equal({ emails: [{ id: "email_1" }] }, result)
    received = @received.pop

    assert_equal "POST /v1/emails HTTP/1.1", received.request_line
    assert_equal "Bearer pno_test", received.headers["authorization"]
    assert_equal "prontuno-ruby/#{Prontuno::VERSION} test-app/1.0", received.headers["user-agent"]
    assert_equal "application/json", received.headers["content-type"]
    assert_equal "application/json", received.headers["accept"]
    assert_equal "key-1", received.headers["idempotency-key"]
    assert_equal "t1", received.headers["x-trace"]
    assert_equal EMAIL.transform_keys(&:to_s), JSON.parse(received.body)
  end

  def test_sends_get_patch_and_delete_requests
    serve do |socket, received|
      if received.request_line.start_with?("DELETE")
        socket.write("HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n")
      else
        write_response(socket, 200, '{"id":"whk_1"}', "RateLimit-Remaining" => "9")
      end
    end
    api = client

    api.webhooks.list(limit: 2)
    api.webhooks.update("whk_1", is_enabled: false)

    assert_equal 9, api.last_response.rate_limit.remaining
    assert_nil api.webhooks.delete("whk_1")
    assert_equal ["GET /v1/webhooks?limit=2 HTTP/1.1", "PATCH /v1/webhooks/whk_1 HTTP/1.1",
                  "DELETE /v1/webhooks/whk_1 HTTP/1.1"], Array.new(3) { @received.pop.request_line }
  end

  def test_parses_api_errors
    serve do |socket, _|
      write_response(socket, 404, '{"error":{"code":"not_found","message":"Email not found"}}',
                     "X-Request-Id" => "req_404")
    end

    error = assert_raises(Prontuno::ApiError) { client.emails.retrieve("email_missing") }
    assert_equal 404, error.status
    assert_equal "not_found", error.code
    assert_equal "Email not found", error.message
    assert_equal "req_404", error.request_id
  end

  def test_rejects_a_declared_oversized_body
    serve { |socket, _| write_response(socket, 200, '{"id":"email_1"}', "Content-Length" => "4096") }

    assert_raises(Prontuno::ResponseSizeError) { client(max_response_size: 1024).emails.retrieve("email_1") }
    assert_equal 1, @received.size
  end

  def test_rejects_an_oversized_chunked_body_while_reading
    serve do |socket, _|
      socket.write("HTTP/1.1 200 OK\r\nConnection: close\r\nTransfer-Encoding: chunked\r\n\r\n")
      8.times { socket.write("400\r\n#{"x" * 1024}\r\n") }
      socket.write("0\r\n\r\n")
    end

    error = assert_raises(Prontuno::ResponseSizeError) { client(max_response_size: 2048).emails.retrieve("email_1") }
    assert_match(/exceeded the maximum size of 2048 bytes/, error.message)
  end

  def test_times_out_a_slow_attempt
    serve { |_, _| sleep 5 }

    error = assert_raises(Prontuno::TimeoutError) { client(timeout: 0.2, max_retries: 0).emails.retrieve("email_1") }
    assert_in_delta 0.2, error.timeout
  end

  def test_times_out_a_body_that_trickles_in
    serve do |socket, _|
      socket.write("HTTP/1.1 200 OK\r\nConnection: close\r\nTransfer-Encoding: chunked\r\n\r\n")
      10.times do
        socket.write("1\r\n \r\n")
        sleep 0.1
      end
      socket.write("0\r\n\r\n")
    end

    assert_raises(Prontuno::TimeoutError) { client(timeout: 0.25, max_retries: 0).emails.retrieve("email_1") }
  end

  def test_reports_refused_connections
    @server.close

    error = assert_raises(Prontuno::ConnectionError) { client(max_retries: 0).emails.retrieve("email_1") }
    refute_kind_of Prontuno::TimeoutError, error
  end
end
