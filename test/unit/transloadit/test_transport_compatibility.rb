require "test_helper"
require "stringio"
require "tempfile"

describe "Faraday transport compatibility" do
  include WebMock::API

  before do
    WebMock.reset!
    @original_trusted_hosts = Transloadit::Request.trusted_hosts
    Transloadit::Request.trusted_hosts = @original_trusted_hosts + ["api2.example.test"]
  end

  after do
    Transloadit::Request.trusted_hosts = @original_trusted_hosts if @original_trusted_hosts
    WebMock.reset!
  end

  it "sends signed GET parameters and the client header to a selected host" do
    endpoint = "https://api2.example.test/assemblies/assembly-id"
    stub_request(:get, /\A#{Regexp.escape(endpoint)}/)
      .to_return(status: 200, body: '{"ok":"ASSEMBLY_COMPLETED"}')

    response = Transloadit::Request.new(endpoint, "secret").get(wait: true)

    _(response["ok"]).must_equal "ASSEMBLY_COMPLETED"
    assert_requested(:get, /\A#{Regexp.escape(endpoint)}/) do |request|
      query = Addressable::URI.parse(request.uri.to_s).query_values
      _(JSON.parse(query.fetch("params"))).must_equal({"wait" => true})
      _(query.fetch("signature")).must_match(/\Asha384:[0-9a-f]{96}\z/)
      _(request.headers.fetch("Transloadit-Client")).must_equal "ruby-sdk:#{Transloadit::VERSION}"
    end
  end

  it "form-encodes signed POST payloads" do
    endpoint = "https://api2.transloadit.com/assemblies"
    stub_request(:post, endpoint)
      .to_return(status: 200, body: '{"ok":"ASSEMBLY_COMPLETED"}')

    Transloadit::Request.new("/assemblies", "secret").post(params: {template_id: "template-id"})

    assert_requested(:post, endpoint) do |request|
      form = URI.decode_www_form(request.body).to_h
      _(JSON.parse(form.fetch("params"))).must_equal({"template_id" => "template-id"})
      _(form.fetch("signature")).must_match(/\Asha384:[0-9a-f]{96}\z/)
      _(request.headers.fetch("Content-Type")).must_match(/\Aapplication\/x-www-form-urlencoded/)
    end
  end

  it "form-encodes signed PUT payloads" do
    endpoint = "https://api2.transloadit.com/templates/template-id"
    stub_request(:put, endpoint)
      .to_return(status: 200, body: '{"ok":"TEMPLATE_UPDATED"}')

    Transloadit::Request.new("/templates/template-id", "secret").put(params: {name: "Updated"})

    assert_requested(:put, endpoint) do |request|
      form = URI.decode_www_form(request.body).to_h
      _(JSON.parse(form.fetch("params"))).must_equal({"name" => "Updated"})
      _(form.fetch("signature")).must_match(/\Asha384:[0-9a-f]{96}\z/)
    end
  end

  it "form-encodes signed DELETE payloads" do
    endpoint = "https://api2.transloadit.com/templates/template-id"
    stub_request(:delete, endpoint)
      .to_return(status: 200, body: '{"ok":"TEMPLATE_DELETED"}')

    Transloadit::Request.new("/templates/template-id", "secret").delete(params: {reason: "cleanup"})

    assert_requested(:delete, endpoint) do |request|
      form = URI.decode_www_form(request.body).to_h
      _(JSON.parse(form.fetch("params"))).must_equal({"reason" => "cleanup"})
      _(form.fetch("signature")).must_match(/\Asha384:[0-9a-f]{96}\z/)
    end
  end

  it "returns non-success responses with SDK-owned status, headers, and body access" do
    endpoint = "https://api2.example.test/assemblies/missing"
    stub_request(:get, endpoint).to_return(
      status: 422,
      headers: {"Retry-After" => "5", "X-Request-Id" => "request-id"},
      body: '{"error":"ASSEMBLY_NOT_FOUND"}'
    )

    response = Transloadit::Request.new(endpoint).get

    _(response).must_be_kind_of Transloadit::Response
    _(response).wont_be_kind_of Faraday::Response
    _(response.code).must_equal 422
    _(response.status).must_equal 422
    _(response.headers).must_equal({retry_after: "5", x_request_id: "request-id"})
    _(response["error"]).must_equal "ASSEMBLY_NOT_FOUND"
  end

  it "returns redirects without following them" do
    endpoint = "https://api2.example.test/assemblies"
    redirect = "https://uploads.example.test/assemblies"
    stub_request(:post, endpoint).to_return(
      status: 302,
      headers: {"Location" => redirect},
      body: "{}"
    )

    response = Transloadit::Request.new(endpoint).post

    _(response.code).must_equal 302
    _(response.headers[:location]).must_equal redirect
    assert_not_requested(:post, redirect)
  end

  it "uploads multiple files after params and signature without closing caller-owned files" do
    endpoint = "https://api2.transloadit.com/assemblies"
    stub_request(:post, endpoint)
      .to_return(status: 200, body: '{"ok":"ASSEMBLY_COMPLETED"}')

    Tempfile.create(["first", ".txt"]) do |first|
      Tempfile.create(["second", ".json"]) do |second|
        first.write("first upload")
        first.flush
        second.write('{"second":"upload"}')
        second.flush

        Transloadit::Request.new("/assemblies", "secret").post(
          params: {steps: {}},
          file_0: first,
          file_1: second
        )

        _(first.closed?).must_equal false
        _(second.closed?).must_equal false
      end
    end

    assert_requested(:post, endpoint) do |request|
      params_position = request.body.index('name="params"')
      signature_position = request.body.index('name="signature"')
      first_position = request.body.index('name="file_0"')
      second_position = request.body.index('name="file_1"')

      _(request.headers.fetch("Content-Type")).must_match(/\Amultipart\/form-data; boundary=/)
      _(params_position).wont_be_nil
      _(signature_position).wont_be_nil
      _(first_position).wont_be_nil
      _(second_position).wont_be_nil
      _(params_position < signature_position).must_equal true
      _(signature_position < first_position).must_equal true
      _(first_position < second_position).must_equal true
      _(request.body).must_include "Content-Type: text/plain"
      _(request.body).must_include "Content-Type: application/json"
      _(request.body).must_include "first upload"
      _(request.body).must_include '{"second":"upload"}'
    end
  end

  it "preserves filename and content type from Rails-style uploaded files" do
    endpoint = "https://api2.transloadit.com/assemblies"
    stub_request(:post, endpoint)
      .to_return(status: 200, body: '{"ok":"ASSEMBLY_COMPLETED"}')

    Tempfile.create(["rails-upload", ".bin"]) do |file|
      file.write("csv contents")
      file.flush
      upload = Object.new
      upload.define_singleton_method(:read) { |*arguments| file.read(*arguments) }
      upload.define_singleton_method(:path) { file.path }
      upload.define_singleton_method(:original_filename) { "report.csv" }
      upload.define_singleton_method(:content_type) { "text/csv" }

      Transloadit::Request.new("/assemblies").post(params: {steps: {}}, file_0: upload)
    end

    assert_requested(:post, endpoint) do |request|
      _(request.body).must_include 'filename="report.csv"'
      _(request.body).must_include "Content-Type: text/csv"
      _(request.body).must_include "csv contents"
    end
  end

  it "uses safe metadata defaults for in-memory uploads" do
    endpoint = "https://api2.transloadit.com/assemblies"
    stub_request(:post, endpoint)
      .to_return(status: 200, body: '{"ok":"ASSEMBLY_COMPLETED"}')
    upload = StringIO.new("memory upload")

    Transloadit::Request.new("/assemblies").post(params: {steps: {}}, file_0: upload)

    _(upload.closed?).must_equal false
    assert_requested(:post, endpoint) do |request|
      _(request.body).must_include 'filename="upload"'
      _(request.body).must_include "Content-Type: application/octet-stream"
      _(request.body).must_include "memory upload"
    end
  end

  it "uses the binary content type when a file extension is unknown" do
    endpoint = "https://api2.transloadit.com/assemblies"
    stub_request(:post, endpoint)
      .to_return(status: 200, body: '{"ok":"ASSEMBLY_COMPLETED"}')

    Tempfile.create(["upload", ".transloadit-unknown"]) do |upload|
      upload.write("unknown upload")
      upload.flush

      Transloadit::Request.new("/assemblies").post(params: {steps: {}}, file_0: upload)
    end

    assert_requested(:post, endpoint) do |request|
      _(request.body).must_include "Content-Type: application/octet-stream"
      _(request.body).must_include "unknown upload"
    end
  end

  it "wraps adapter failures and retains the original error as the cause" do
    endpoint = "https://api2.example.test/assemblies/assembly-id"
    stub_request(:get, endpoint).to_timeout

    error = assert_raises Transloadit::Exception::RequestFailed do
      Transloadit::Request.new(endpoint).get
    end

    _(error.message).must_equal "Transloadit request failed"
    _(error.cause).must_be_kind_of Faraday::ConnectionFailed
  end

  it "ignores caller blocks on GET requests with a timeout" do
    endpoint = "https://api2.example.test/assemblies/assembly-id"
    stub_request(:get, endpoint).to_return(body: '{"ok":"ASSEMBLY_COMPLETED"}')

    response = Transloadit::Request.new(endpoint, timeout: 5).get { flunk "get yielded to the caller" }
    _(response["ok"]).must_equal "ASSEMBLY_COMPLETED"
  end

  it "bounds per-request Faraday timeouts without leaking timeout into query params" do
    endpoint = "https://api2.example.test/assemblies/assembly-id"
    captured = nil
    request = Transloadit::Request.new(endpoint, timeout: 2.5)
    test_connection = Faraday.new(url: "https://api2.example.test") do |connection|
      connection.options.open_timeout = 1.0
      connection.options.read_timeout = 10.0
      connection.options.timeout = 60.0
      connection.adapter :test do |stub|
        stub.get("/assemblies/assembly-id") do |env|
          captured = {
            url: env.url.to_s,
            headers: env.request_headers.dup,
            options: env.request.to_h
          }
          [200, {}, '{"ok":"ASSEMBLY_COMPLETED"}']
        end
      end
    end

    with_singleton_method(request, :connection_for, proc { |_base_url| test_connection }) do
      response = request.get
      _(response["ok"]).must_equal "ASSEMBLY_COMPLETED"
    end

    _(captured[:url]).must_equal endpoint
    _(captured[:headers].fetch("Transloadit-Client")).must_equal "ruby-sdk:#{Transloadit::VERSION}"
    _(captured[:options][:timeout]).must_equal 2.5
    _(captured[:options][:read_timeout]).must_equal 2.5
    _(captured[:options][:write_timeout]).must_equal 2.5
    # Shorter existing open_timeout on the connection is preserved rather than loosened.
    _(captured[:options][:open_timeout]).must_equal 1.0
  end

  it "does not loosen phase timeouts when only connection timeout is smaller than request timeout" do
    endpoint = "https://api2.example.test/assemblies/assembly-id"
    captured = nil
    request = Transloadit::Request.new(endpoint, timeout: 10.0)
    test_connection = Faraday.new(url: "https://api2.example.test") do |connection|
      connection.options.timeout = 1.0
      connection.adapter :test do |stub|
        stub.get("/assemblies/assembly-id") do |env|
          captured = env.request.to_h
          [200, {}, '{"ok":"ASSEMBLY_COMPLETED"}']
        end
      end
    end

    with_singleton_method(request, :connection_for, proc { |_base_url| test_connection }) do
      request.get
    end

    _(captured[:timeout]).must_equal 1.0
    _(captured[:open_timeout]).must_equal 1.0
    _(captured[:read_timeout]).must_equal 1.0
    _(captured[:write_timeout]).must_equal 1.0
  end

  it "bounds long requests on other adapters independently of Net::HTTP defaults" do
    captured = nil
    connection = Faraday.new(url: "https://api2.example.test") do |conn|
      conn.adapter :test do |stub|
        stub.get("/assemblies/assembly-id") do |env|
          captured = env.request.to_h
          [200, {}, '{"ok":"ASSEMBLY_COMPLETED"}']
        end
      end
    end

    request = Transloadit::Request.new("https://api2.example.test/assemblies/assembly-id", timeout: 90)
    with_singleton_method(Net::HTTP, :default_configuration, proc { {open_timeout: 2} }) do
      with_singleton_method(request, :connection_for, proc { |_base_url| connection }) { request.get }
    end

    _(captured.values_at(:timeout, :open_timeout, :read_timeout, :write_timeout)).must_equal [90, 90, 90, 90]
  end

  def net_http_timeouts(timeout, adapter: :net_http)
    endpoint = "https://api2.example.test/assemblies/assembly-id"
    stub_request(:get, endpoint).to_return(body: '{"ok":"ASSEMBLY_COMPLETED"}')
    captured = nil
    connection = Faraday.new(url: "https://api2.example.test") do |conn|
      conn.adapter adapter do |http|
        captured = [http.open_timeout, http.read_timeout, http.write_timeout]
      end
    end
    request = Transloadit::Request.new(endpoint, timeout: timeout)
    with_singleton_method(request, :connection_for, proc { |_base_url| connection }) { request.get }
    captured
  end

  it "keeps Net::HTTP's default phase timeouts for long requests" do
    _(net_http_timeouts(599)).must_equal [60, 60, 60]
  end

  it "preserves shorter Net::HTTP defaults for inherited adapters" do
    adapter = Class.new(Faraday::Adapter::NetHttp)
    _(net_http_timeouts(90, adapter: adapter)).must_equal [60, 60, 60]
  end

  it "respects Net::HTTP.default_configuration when capping per-request timeouts" do
    skip "Net::HTTP.default_configuration unavailable" unless Net::HTTP.respond_to?(:default_configuration)

    with_singleton_method(Net::HTTP, :default_configuration, proc { {open_timeout: 2, read_timeout: 120} }) do
      _(net_http_timeouts(10)).must_equal [2, 10, 10]
      _(net_http_timeouts(90)).must_equal [2, 90, 60]
    end
  end

  it "rejects invalid per-request timeout values" do
    [0, -1, Float::INFINITY, Float::NAN, "5", Complex(1, 1)].each do |invalid_timeout|
      assert_raises(ArgumentError, "Expected ArgumentError for #{invalid_timeout.inspect}") do
        Transloadit::Request.new("https://api2.example.test/assemblies/assembly-id", timeout: invalid_timeout)
      end
    end
  end
end
