require "test_helper"

describe Transloadit::Response do
  request_uri = "https://api2.jane.transloadit.com/assemblies/76fe5df1c93a0a530f3e583805cf98b4"

  it "must allow initialization" do
    response = Transloadit::Response.new(body: "{}", headers: {}, status: 200)
    _(response.class).must_equal Transloadit::Response
  end

  it "must decode booleans and null in a JSON response" do
    response = Transloadit::Response.new(body: '{"ok":true,"results":[false,null]}', headers: {}, status: 200)

    _(response.body).must_equal({"ok" => true, "results" => [false, nil]})
  end

  it "must preserve the parser error and original body for invalid JSON" do
    response = Transloadit::Response.new(body: "invalid JSON", headers: {}, status: 500)

    error = assert_raises(MultiJson::ParseError) { response.body }
    _(error.data).must_equal "invalid JSON"
  end

  it "must honor symbolized keys in the adapter defaults" do
    adapter = MultiJson.adapter
    original_defaults = adapter.default_load_options
    original_options = adapter.load_options
    adapter.defaults(:load, symbolize_keys: true)
    adapter.load_options = nil

    response = Transloadit::Response.new(body: '{"ok":true}', headers: {}, status: 200)
    _(response.body).must_equal({ok: true})
  ensure
    adapter.defaults(:load, original_defaults)
    adapter.load_options = original_options.equal?(original_defaults) ? nil : original_options
  end

  if JSON::VERSION.to_i >= 3
    [[MultiJson, :create_additions], [MultiJson.adapter, :quirks_mode]].each do |config, option|
      it "must let JSON 3 reject an explicitly configured #{option} option" do
        original_options = config.load_options
        config.load_options = {option => true}
        response = Transloadit::Response.new(body: "{}", headers: {}, status: 200)

        error = assert_raises(ArgumentError) { response.body }
        _(error.message).must_include option.to_s
      ensure
        config.load_options = original_options
      end
    end

    it "must reject invalid UTF-8 bytes in a binary JSON body" do
      body = %({"message":"\xff"}).b
      response = Transloadit::Response.new(body: body, headers: {}, status: 200)

      error = assert_raises(MultiJson::ParseError) { response.body }
      _(error.data).must_equal body
    end

    it "must let global string keys override the adapter's symbolized keys" do
      adapter = MultiJson.adapter
      original_adapter_options = adapter.load_options
      original_global_options = MultiJson.load_options
      adapter.load_options = {symbolize_keys: true}
      MultiJson.load_options = {symbolize_names: false}

      response = Transloadit::Response.new(body: '{"ok":true}', headers: {}, status: 200)
      _(response["ok"]).must_equal true
    ensure
      adapter.load_options = original_adapter_options
      MultiJson.load_options = original_global_options
    end
  end

  it "must reject blank bodies regardless of the installed MultiJson version" do
    [nil, "", " \n"].each do |body|
      response = Transloadit::Response.new(body: body, headers: {}, status: 204)

      error = assert_raises(Transloadit::Exception::InvalidResponse) { response.body }
      _(error.status).must_equal 204
    end
  end

  it "must replace body, headers, and status together" do
    response = Transloadit::Response.new(
      body: '{"ok":"ASSEMBLY_EXECUTING"}',
      headers: {"X-Request-Id" => "old-request"},
      status: 202
    )
    replacement = Transloadit::Response.new(
      body: '{"ok":"ASSEMBLY_COMPLETED"}',
      headers: {"X-Request-Id" => "new-request"},
      status: 200
    )

    _(response.body.fetch("ok")).must_equal "ASSEMBLY_EXECUTING"
    returned = response.replace(replacement)

    _(returned).must_be_same_as response
    _(response["ok"]).must_equal "ASSEMBLY_COMPLETED"
    _(response.headers).must_equal({x_request_id: "new-request"})
    _(response.code).must_equal 200
    _(response.status).must_equal 200
  end

  it "must parse a successful body only once" do
    response = Transloadit::Response.new(body: '{"ok":"ASSEMBLY_COMPLETED"}', headers: {}, status: 200)
    calls = 0
    parser = Transloadit::JsonParser.method(:load)
    with_singleton_method(Transloadit::JsonParser, :load, proc { |raw|
      calls += 1
      parser.call(raw)
    }) do
      parsed = response.body
      _(response.body).must_be_same_as parsed
      _(response["ok"]).must_equal "ASSEMBLY_COMPLETED"
      _(response.inspect).must_equal parsed.inspect
    end

    _(calls).must_equal 1
  end

  it "must preserve array bodies" do
    response = Transloadit::Response.new(body: '[{"assembly_id":"assembly-id"}]', headers: {}, status: 200)

    _(response.body).must_equal [{"assembly_id" => "assembly-id"}]
  end

  it "must memoize JSON null and false without changing their values" do
    null_response = Transloadit::Response.new(body: "null", headers: {}, status: 200)
    false_response = Transloadit::Response.new(body: "false", headers: {}, status: 200)
    assert_nil null_response.body
    _(false_response.body).must_equal false

    with_singleton_method(Transloadit::JsonParser, :load, proc { |_raw| raise "Body was parsed again" }) do
      assert_nil null_response.body
      _(false_response.body).must_equal false
    end
  end

  it "must expose invalid-response diagnostics without including the body in the message" do
    raw_body = "<html>Proxy error: sensitive upstream diagnostics</html>"
    response = Transloadit::Response.new(body: raw_body, headers: {}, status: 502)

    error = assert_raises(Transloadit::Exception::InvalidResponse) { response.body }

    _(error.status).must_equal 502
    _(error.raw_body).must_equal raw_body
    _(error.cause).must_be_kind_of MultiJson::ParseError
    _(error.message).must_equal "Transloadit returned invalid JSON (HTTP 502)"
    _(error.message).wont_include "sensitive"
  end

  it "must keep invalid responses rescuable as MultiJson parse errors" do
    response = Transloadit::Response.new(body: "invalid JSON", headers: {}, status: 500)

    error = assert_raises(MultiJson::ParseError) { response.body }
    _(error).must_be_kind_of Transloadit::Exception::InvalidResponse
    _(error.data).must_equal "invalid JSON"
  end

  it "must wrap parse failures raised through attribute access" do
    response = Transloadit::Response.new(body: "", headers: {}, status: 503)

    error = assert_raises(Transloadit::Exception::InvalidResponse) { response["ok"] }
    _(error.status).must_equal 503
  end

  it "must reject whitespace-only bodies" do
    response = Transloadit::Response.new(body: " \n\t", headers: {}, status: 502)

    assert_raises(Transloadit::Exception::InvalidResponse) { response.body }
  end

  it "must discard a parsed body when a replacement contains invalid JSON" do
    response = Transloadit::Response.new(body: '{"ok":"ASSEMBLY_EXECUTING"}', headers: {}, status: 200)
    _(response.body.fetch("ok")).must_equal "ASSEMBLY_EXECUTING"
    replacement = Transloadit::Response.new(body: "upstream failure", headers: {}, status: 502)

    response.replace(replacement)
    error = assert_raises(Transloadit::Exception::InvalidResponse) { response.body }
    _(error.status).must_equal 502

    response.replace(Transloadit::Response.new(body: '{"ok":"ASSEMBLY_COMPLETED"}', headers: {}, status: 200))
    _(response["ok"]).must_equal "ASSEMBLY_COMPLETED"
  end

  describe "when initialized" do
    before do
      VCR.use_cassette "fetch_assembly_ok" do
        @response = Transloadit::Request.new(request_uri).get
      end
    end

    it "must parse the body" do
      _(@response.body).must_be_kind_of Hash
    end

    it "must allow access to body attributes" do
      %w[ok message assembly_id assembly_ssl_url].each do |attribute|
        _(@response[attribute]).must_equal @response.body[attribute]
      end
    end

    it "must allow access to body attributes as symbols" do
      [:ok, :message, :assembly_id, :assembly_ssl_url].each do |attribute|
        _(@response[attribute]).must_equal @response.body[attribute.to_s]
      end
    end

    it "must inspect as the body" do
      _(@response.inspect).must_equal @response.body.inspect
    end
  end

  describe "when extended as an assembly" do
    before do
      VCR.use_cassette "fetch_assembly_ok" do
        @response = Transloadit::Request.new(request_uri).get.extend!(Transloadit::Response::Assembly)
      end
    end

    it "must allow checking for completion" do
      _(@response.completed?).must_equal true
      _(@response.finished?).must_equal true
      _(@response.error?).must_equal false
    end

    # TODO: can this be tested better?
    it "must allow reloading the assembly" do
      VCR.use_cassette "fetch_assembly_ok", allow_playback_repeats: true do
        _(@response.object_id)
          .must_equal @response.reload!.object_id
      end
    end

    it "must allow canceling" do
      VCR.use_cassette "cancel_assembly" do
        @response.cancel!

        _(@response.completed?).must_equal false
        _(@response["ok"]).must_equal "ASSEMBLY_CANCELED"
        _(@response.canceled?).must_equal true
        _(@response.finished?).must_equal true
      end
    end
  end

  describe "long-running assembly" do
    before do
      VCR.use_cassette "fetch_assembly_executing" do
        @response = Transloadit::Request.new(request_uri).get.extend!(Transloadit::Response::Assembly)
      end
    end

    it "must allow reloading until finished" do
      _(@response.finished?).must_equal false

      VCR.use_cassette "fetch_assembly_ok" do
        VCR.use_cassette "fetch_assembly_executing" do
          @response.reload_until_finished!
        end
      end

      _(@response.finished?).must_equal true
    end

    it "must raise exception if reload until finished tries exceeded" do
      assert_raises Transloadit::Exception::ReloadLimitReached do
        VCR.use_cassette "fetch_assembly_executing", allow_playback_repeats: true do
          @response.reload_until_finished! tries: 1
        end
      end
    end

    it "must retry status rate limits at the original URL after retryIn" do
      WebMock.reset!
      response = Transloadit::Response.new(
        body: MultiJson.dump(ok: "ASSEMBLY_EXECUTING", assembly_ssl_url: request_uri),
        headers: {}, status: 200
      ).extend!(Transloadit::Response::Assembly)
      WebMock.stub_request(:get, request_uri).to_return(
        {status: 429, body: '{"error":"ASSEMBLY_STATUS_FETCHING_RATE_LIMIT_REACHED","info":{"retryIn":5}}'},
        {status: 200, body: '{"ok":"ASSEMBLY_COMPLETED"}'}
      )
      delays = []

      with_singleton_method(response, :sleep, proc { |delay| delays << delay }) do
        _(response.reload_until_finished!(tries: 2)).must_be_same_as response
      end

      _(delays).must_equal [1, 5]
      _(response.completed?).must_equal true
      _(response.assembly_ssl_url).must_equal request_uri
      WebMock.assert_requested(:get, request_uri, times: 2)
    ensure
      WebMock.reset!
    end

    it "must retain the status URL when manually reloading after a rate limit" do
      WebMock.reset!
      WebMock.stub_request(:get, request_uri).to_return(
        {status: 429, body: '{"error":"ASSEMBLY_STATUS_FETCHING_RATE_LIMIT_REACHED"}'},
        {status: 200, body: '{"ok":"ASSEMBLY_COMPLETED"}'}
      )

      @response.reload!
      _(@response.status_rate_limit?).must_equal true
      _(@response.finished?).must_equal false
      _(@response.wait_time).must_equal 0
      @response.reload!

      _(@response.completed?).must_equal true
      WebMock.assert_requested(:get, request_uri, times: 2)
    ensure
      WebMock.reset!
    end

    it "must still stop polling at the tries limit when status requests are rate limited" do
      WebMock.reset!
      WebMock.stub_request(:get, request_uri).to_return(
        status: 429, body: '{"error":"ASSEMBLY_STATUS_FETCHING_RATE_LIMIT_REACHED"}'
      )

      with_singleton_method(@response, :sleep, proc { |_delay| }) do
        assert_raises Transloadit::Exception::ReloadLimitReached do
          @response.reload_until_finished!(tries: 2)
        end
      end

      _(@response.finished?).must_equal false
      WebMock.assert_requested(:get, request_uri, times: 2)
    ensure
      WebMock.reset!
    end

    it "must fall back to a numeric Retry-After header for status rate limits" do
      WebMock.reset!
      WebMock.stub_request(:get, request_uri).to_return(
        {status: 429, headers: {"Retry-After" => "7"},
         body: '{"error":"ASSEMBLY_STATUS_FETCHING_RATE_LIMIT_REACHED"}'},
        {status: 200, body: '{"ok":"ASSEMBLY_COMPLETED"}'}
      )
      delays = []

      with_singleton_method(@response, :sleep, proc { |delay| delays << delay }) do
        @response.reload_until_finished!(tries: 2)
      end

      _(delays).must_equal [1, 7]
      _(@response.completed?).must_equal true
    ensure
      WebMock.reset!
    end

    it "must ignore Retry-After dates and malformed retryIn values" do
      response = Transloadit::Response.new(
        body: '{"error":"ASSEMBLY_STATUS_FETCHING_RATE_LIMIT_REACHED","info":"unavailable"}',
        headers: {"Retry-After" => "Wed, 21 Oct 2026 07:28:00 GMT"}, status: 429
      ).extend!(Transloadit::Response::Assembly)

      _(response.wait_time).must_equal 0
    end

    it "must cancel at the original URL after a status rate limit" do
      WebMock.reset!
      WebMock.stub_request(:get, request_uri).to_return(
        status: 429, body: '{"error":"ASSEMBLY_STATUS_FETCHING_RATE_LIMIT_REACHED"}'
      )
      WebMock.stub_request(:delete, request_uri).to_return(body: '{"ok":"ASSEMBLY_CANCELED"}')

      @response.reload!
      @response.cancel!

      _(@response.canceled?).must_equal true
      WebMock.assert_requested(:delete, request_uri)
    ensure
      WebMock.reset!
    end

    it "must reject a reload without a status URL before making a request" do
      response = Transloadit::Response.new(body: "{}", headers: {}, status: 200)
        .extend!(Transloadit::Response::Assembly)

      assert_raises(ArgumentError) { response.reload! }
    end

    it "must reject untrusted, HTTP, relative, and malformed assembly_ssl_url on reload! and cancel!" do
      WebMock.reset!
      client = Transloadit.new(key: "workspace-key", secret: "workspace-secret")
      bad_urls = [
        nil,
        "",
        123,
        "/assemblies/123",
        "assemblies/123",
        "//api2.transloadit.com/assemblies/123",
        "https:///assemblies/123",
        "http://api2-jane.transloadit.com/assemblies/123",
        "https://evil.example/assemblies/123",
        "https://transloadit.com/assemblies/123",
        "https://not-transloadit.com/assemblies/123",
        "https://api2.transloadit.com.evil.example/assemblies/123",
        "https://api2.transloadit.dev/assemblies/123",
        "https://user:pass@api2-jane.transloadit.com/assemblies/123",
        "https://@api2-jane.transloadit.com/assemblies/123",
        "https://:@api2-jane.transloadit.com/assemblies/123",
        "https://api2-jane.transloadit.com//assemblies/123",
        "mailto:hello",
        "not a valid url ://"
      ]

      bad_urls.each do |bad_url|
        payload = MultiJson.dump(ok: "ASSEMBLY_EXECUTING", assembly_ssl_url: bad_url)
        unsigned = Transloadit::Response.new(body: payload, headers: {}, status: 200)
          .extend!(Transloadit::Response::Assembly)
        signed = Transloadit::Response.new(body: payload, headers: {}, status: 200)
          .extend!(Transloadit::Response::Assembly)
        signed.transloadit = client

        assert_raises(ArgumentError, "Expected reload! to reject #{bad_url.inspect}") { unsigned.reload! }
        assert_raises(ArgumentError, "Expected unsigned cancel! to reject #{bad_url.inspect}") { unsigned.cancel! }
        assert_raises(ArgumentError, "Expected signed cancel! to reject #{bad_url.inspect}") { signed.cancel! }
      end

      WebMock.assert_not_requested(:any, /.*/)
    ensure
      WebMock.reset!
    end

    it "must follow configured trusted hosts for reload! and cancel! and not follow redirects" do
      WebMock.reset!
      original_hosts = Transloadit::Request.trusted_hosts
      dev_url = "https://api2-jane.eu-west-1.transloadit.dev/assemblies/123"
      redirect_url = "https://evil.example/assemblies/123"
      Transloadit::Request.trusted_hosts = original_hosts + ["*.transloadit.dev"]

      WebMock.stub_request(:get, dev_url).to_return(
        status: 302,
        headers: {"Location" => redirect_url},
        body: '{"ok":"ASSEMBLY_EXECUTING"}'
      )
      WebMock.stub_request(:delete, dev_url).to_return(
        status: 200,
        body: '{"ok":"ASSEMBLY_CANCELED"}'
      )

      response = Transloadit::Response.new(
        body: MultiJson.dump(ok: "ASSEMBLY_EXECUTING", assembly_ssl_url: dev_url),
        headers: {}, status: 200
      ).extend!(Transloadit::Response::Assembly)

      response.reload!
      _(response.status).must_equal 302
      _(response.headers[:location]).must_equal redirect_url
      WebMock.assert_not_requested(:get, redirect_url)

      response.cancel!
      _(response.canceled?).must_equal true
      WebMock.assert_requested(:delete, dev_url)

      Transloadit::Request.trusted_hosts = original_hosts
      assert_raises(ArgumentError) { response.reload! }
      assert_raises(ArgumentError) { response.cancel! }
    ensure
      Transloadit::Request.trusted_hosts = original_hosts if original_hosts
      WebMock.reset!
    end
  end

  describe "statuses" do
    it "must allow checking for upload" do
      VCR.use_cassette "fetch_assembly_uploading" do
        @response = Transloadit::Request.new(request_uri).get.extend!(Transloadit::Response::Assembly)
      end

      _(@response.finished?).must_equal false
      _(@response.uploading?).must_equal true
      _(@response.error?).must_equal false
    end

    it "must allow to check for executing" do
      VCR.use_cassette "fetch_assembly_executing" do
        @response = Transloadit::Request.new(request_uri).get.extend!(Transloadit::Response::Assembly)
      end

      _(@response.finished?).must_equal false
      _(@response.executing?).must_equal true
      _(@response.error?).must_equal false
    end

    it "must allow to check for replaying" do
      VCR.use_cassette "replay_assembly" do
        @response = Transloadit::Request.new(
          "https://api2.transloadit.com/assemblies/55c965a063a311e6ba2d379ef10b28f7/replay"
        ).post.extend!(Transloadit::Response::Assembly)
      end

      _(@response.finished?).must_equal false
      _(@response.replaying?).must_equal true
      _(@response.error?).must_equal false
    end

    it "must allow to check for aborted" do
      VCR.use_cassette "fetch_assembly_aborted" do
        @response = Transloadit::Request.new(request_uri).get.extend!(Transloadit::Response::Assembly)
      end

      _(@response.finished?).must_equal true
      _(@response.aborted?).must_equal true
    end

    it "must allow to check for errors" do
      VCR.use_cassette "fetch_assembly_errors" do
        @response = Transloadit::Request.new(request_uri).get.extend!(Transloadit::Response::Assembly)
      end

      _(@response.error?).must_equal true
      _(@response.finished?).must_equal true
    end
  end
end
