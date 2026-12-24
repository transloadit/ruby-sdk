$:.unshift File.dirname(__FILE__)
$:.unshift File.expand_path("../../lib", __FILE__)

if ENV["COVERAGE"] != "0"
  require "simplecov"
  SimpleCov.start do
    add_filter "/test/"
    enable_coverage :branch
  end

  require "simplecov-cobertura"
  SimpleCov.formatter = SimpleCov::Formatter::CoberturaFormatter
end

require "minitest/autorun"
require "transloadit"
require "vcr"
require "open3"
require "json"
require "faraday"
require "socket"

VCR.configure do |c|
  c.cassette_library_dir = "test/fixtures/cassettes"
  c.default_cassette_options = {record: :none}
  c.hook_into :webmock
end

def values_from_post_body(body)
  Addressable::URI.parse("?" + CGI.unescape(body)).query_values
end

module TransloaditCliHelpers
  TRANSLOADIT_CLI_PACKAGE = ENV.fetch("TRANSLOADIT_CLI_PACKAGE", "transloadit@4.0.5")

  def run_transloadit_cli(command, payload, key:, secret:, algorithm: nil)
    return nil unless ENV["TEST_NODE_PARITY"] == "1"

    env = {
      "TRANSLOADIT_KEY" => key,
      "TRANSLOADIT_SECRET" => secret,
      "TRANSLOADIT_AUTH_KEY" => key,
      "TRANSLOADIT_AUTH_SECRET" => secret
    }

    args = [
      "npm", "exec", "--yes", "--package", TRANSLOADIT_CLI_PACKAGE, "--",
      "transloadit", command
    ]
    args += ["--algorithm", algorithm] if algorithm

    stdout, stderr, status = Open3.capture3(env, *args, stdin_data: JSON.dump(payload))
    raise "transloadit CLI #{command} failed: #{stderr}" unless status.success?

    stdout.strip
  end

  def run_transloadit_smart_sig(payload, key:, secret:)
    cli_payload = {
      workspace: payload.fetch(:workspace),
      template: payload.fetch(:template),
      input: payload.fetch(:input)
    }
    cli_payload[:url_params] = payload[:url_params] if payload.key?(:url_params)
    cli_payload[:expire_at_ms] = payload[:expire_at_ms] if payload.key?(:expire_at_ms)

    run_transloadit_cli("smart_sig", cli_payload, key: key, secret: secret)
  end

  def run_transloadit_sig(payload, key:, secret:, algorithm: nil)
    output = run_transloadit_cli("sig", payload, key: key, secret: secret, algorithm: algorithm)
    output && JSON.parse(output)
  end
end

Minitest::Test.include(TransloaditCliHelpers)

module SingletonMethodOverrideHelpers
  def with_singleton_method(target, name, implementation)
    eigenclass = target.singleton_class

    backup = "__orig_#{name}_for_test__"
    had_method = eigenclass.method_defined?(name) || eigenclass.private_method_defined?(name)
    eigenclass.send(:alias_method, backup, name) if had_method

    target.define_singleton_method(name, &implementation)
    yield
  ensure
    eigenclass = target.singleton_class
    if eigenclass.method_defined?(name) || eigenclass.private_method_defined?(name)
      eigenclass.send(:remove_method, name)
    end
    if had_method
      eigenclass.send(:alias_method, name, backup)
      if eigenclass.method_defined?(backup) || eigenclass.private_method_defined?(backup)
        eigenclass.send(:remove_method, backup)
      end
    end
  end
end

Minitest::Test.include(SingletonMethodOverrideHelpers)

module RequestTargetHelpers
  # Records the raw request lines at a local server, because WebMock normalizes URLs.
  # Returns the verb, the path without its query, and the origin that was requested.
  def request_targets
    targets = []
    origin = nil
    server = TCPServer.new("127.0.0.1", 0)
    thread = Thread.new do
      loop do
        socket = server.accept
        verb, target = socket.gets.split(" ")
        targets << [verb, target.split("?", 2).first, origin]
        length = 0
        while (line = socket.gets.chomp) != ""
          length = line[/\d+/].to_i if line.match?(/\Acontent-length:/i)
        end
        socket.read(length)
        socket.write("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}")
        socket.close
      end
    end

    original = Faraday.method(:new)
    local = lambda do |url:, **options, &block|
      origin = url
      original.call(url: "http://127.0.0.1:#{server.addr[1]}", **options, &block)
    end
    VCR.turned_off do
      WebMock.disable_net_connect!(allow: "127.0.0.1:#{server.addr[1]}")
      with_singleton_method(Faraday, :new, local) { yield }
    ensure
      WebMock.disable_net_connect!
    end
    targets
  ensure
    thread&.kill
    server&.close
  end
end

Minitest::Test.include(RequestTargetHelpers)
