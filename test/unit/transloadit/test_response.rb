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

    it "must ignore caller blocks when reloading with a timeout" do
      VCR.use_cassette "fetch_assembly_ok" do
        @response.reload!(timeout: 5) { flunk "reload! yielded to the caller" }
      end
      _(@response.completed?).must_equal true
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

    it "must preserve the original validated status URL even if a replacement sends a different or invalid URL" do
      WebMock.reset!
      original_hosts = Transloadit::Request.trusted_hosts
      Transloadit::Request.trusted_hosts = original_hosts + ["api2.example.test:8443"]
      custom_url = "https://api2.example.test:8443/assemblies/abc"
      response = Transloadit::Response.new(
        body: MultiJson.dump(ok: "ASSEMBLY_EXECUTING", assembly_ssl_url: custom_url),
        headers: {}, status: 200
      ).extend!(Transloadit::Response::Assembly)

      response.replace(Transloadit::Response.new(
        body: '{"error":"ASSEMBLY_STATUS_FETCHING_RATE_LIMIT_REACHED","assembly_ssl_url":"http://evil.example/assemblies/1"}',
        headers: {}, status: 429
      ))

      _(response.assembly_ssl_url).must_equal custom_url
      _(response.assembly_ssl_url.frozen?).must_equal true

      WebMock.stub_request(:get, custom_url).to_return(
        status: 200, body: '{"ok":"ASSEMBLY_COMPLETED"}'
      )
      response.reload!
      _(response.completed?).must_equal true
      WebMock.assert_requested(:get, custom_url, times: 1)
    ensure
      Transloadit::Request.trusted_hosts = original_hosts if original_hosts
      WebMock.reset!
    end

    it "must return promptly without sleeping or reloading for already finished assemblies" do
      WebMock.reset!
      [
        {ok: "ASSEMBLY_COMPLETED"},
        {ok: "ASSEMBLY_CANCELED"},
        {ok: "REQUEST_ABORTED"},
        {error: "INVALID_FORM_DATA"}
      ].each do |payload|
        response = Transloadit::Response.new(
          body: MultiJson.dump(payload.merge(assembly_ssl_url: request_uri)),
          headers: {}, status: 200
        ).extend!(Transloadit::Response::Assembly)
        slept = false

        with_singleton_method(response, :sleep, proc { |_delay| slept = true }) do
          _(response.reload_until_finished!(timeout: 0, tries: 0)).must_be_same_as response
        end

        _(slept).must_equal false
      end
      WebMock.assert_not_requested(:any, /.*/)
    ensure
      WebMock.reset!
    end

    it "must apply bounded 1.5x backoff capped at max_interval during normal polling" do
      WebMock.reset!
      WebMock.stub_request(:get, request_uri).to_return(
        {status: 200, body: '{"ok":"ASSEMBLY_EXECUTING"}'},
        {status: 200, body: '{"ok":"ASSEMBLY_EXECUTING"}'},
        {status: 200, body: '{"ok":"ASSEMBLY_EXECUTING"}'},
        {status: 200, body: '{"ok":"ASSEMBLY_EXECUTING"}'},
        {status: 200, body: '{"ok":"ASSEMBLY_EXECUTING"}'},
        {status: 200, body: '{"ok":"ASSEMBLY_EXECUTING"}'},
        {status: 200, body: '{"ok":"ASSEMBLY_EXECUTING"}'},
        {status: 200, body: '{"ok":"ASSEMBLY_COMPLETED"}'}
      )
      delays = []

      with_singleton_method(@response, :sleep, proc { |delay| delays << delay }) do
        _(@response.reload_until_finished!(tries: 10)).must_be_same_as @response
      end

      _(delays).must_equal [1.0, 1.5, 2.25, 3.375, 5.0625, 7.59375, 8.0, 8.0]
      _(@response.completed?).must_equal true
    ensure
      WebMock.reset!
    end

    it "must apply 2x backoff on repeated throttling while honoring info.retryIn and capping client backoff" do
      WebMock.reset!
      WebMock.stub_request(:get, request_uri).to_return(
        {status: 429, body: '{"error":"ASSEMBLY_STATUS_FETCHING_RATE_LIMIT_REACHED","info":{"retryIn":5}}'},
        {status: 429, body: '{"error":"ASSEMBLY_STATUS_FETCHING_RATE_LIMIT_REACHED","info":{"retryIn":3}}'},
        {status: 429, body: '{"error":"ASSEMBLY_STATUS_FETCHING_RATE_LIMIT_REACHED"}'},
        {status: 429, body: '{"error":"ASSEMBLY_STATUS_FETCHING_RATE_LIMIT_REACHED","info":{"retryIn":12}}'},
        {status: 200, body: '{"ok":"ASSEMBLY_EXECUTING"}'},
        {status: 200, body: '{"ok":"ASSEMBLY_COMPLETED"}'}
      )
      delays = []

      with_singleton_method(@response, :sleep, proc { |delay| delays << delay }) do
        _(@response.reload_until_finished!(tries: 10)).must_be_same_as @response
      end

      # Intervals: start 1.0 -> throttle 2.0 (retryIn 5 => 5) -> throttle 4.0 (retryIn 3 => 4.0)
      # -> throttle 8.0 (retryIn 0 => 8.0) -> throttle 8.0 (retryIn 12 => 12) -> normal 8.0 => 8.0
      _(delays).must_equal [1.0, 5, 4.0, 8.0, 12, 8.0]
      _(@response.completed?).must_equal true
    ensure
      WebMock.reset!
    end

    it "must honor custom interval and max_interval options" do
      WebMock.reset!
      WebMock.stub_request(:get, request_uri).to_return(
        {status: 200, body: '{"ok":"ASSEMBLY_EXECUTING"}'},
        {status: 200, body: '{"ok":"ASSEMBLY_EXECUTING"}'},
        {status: 200, body: '{"ok":"ASSEMBLY_COMPLETED"}'}
      )
      delays = []

      with_singleton_method(@response, :sleep, proc { |delay| delays << delay }) do
        @response.reload_until_finished!(tries: 5, interval: 0.5, max_interval: 1.0)
      end

      _(delays).must_equal [0.5, 0.75, 1.0]
    ensure
      WebMock.reset!
    end

    it "keeps polling an executing Assembly when the error field has no status code" do
      WebMock.reset!
      WebMock.stub_request(:get, request_uri).to_return(body: '{"ok":"ASSEMBLY_COMPLETED"}')
      [false, "", "  "].each do |placeholder|
        response = Transloadit::Response.new(
          body: MultiJson.dump(ok: "ASSEMBLY_EXECUTING", error: placeholder, assembly_ssl_url: request_uri),
          headers: {}, status: 200
        ).extend!(Transloadit::Response::Assembly)
        _(response.error?).must_equal false
        with_singleton_method(response, :sleep, proc { |_delay| }) do
          _(response.reload_until_finished!(tries: 1)).must_be_same_as response
        end
        _(response.completed?).must_equal true
      end
      WebMock.assert_requested(:get, request_uri, times: 3)
    ensure
      WebMock.reset!
    end

    it "must stop immediately on terminal assembly errors without retrying" do
      WebMock.reset!
      WebMock.stub_request(:get, request_uri).to_return(
        {status: 429, body: '{"error":"ASSEMBLY_STATUS_FETCHING_RATE_LIMIT_REACHED","info":{"retryIn":2}}'},
        {status: 200, body: '{"error":"INVALID_FORM_DATA","message":"bad input"}'},
        {status: 200, body: '{"ok":"ASSEMBLY_COMPLETED"}'}
      )
      delays = []

      with_singleton_method(@response, :sleep, proc { |delay| delays << delay }) do
        _(@response.reload_until_finished!(tries: 5)).must_be_same_as @response
      end

      _(delays).must_equal [1.0, 2]
      _(@response.error?).must_equal true
      _(@response.status_rate_limit?).must_equal false
      _(@response.finished?).must_equal true
      _(@response["error"]).must_equal "INVALID_FORM_DATA"
      WebMock.assert_requested(:get, request_uri, times: 2)
    ensure
      WebMock.reset!
    end

    it "must raise ReloadTimeout using monotonic time and bound sleeps and transport timeouts by remaining budget" do
      WebMock.reset!
      now = 100.0
      delays = []
      request_timeouts = []
      connection = Faraday.new(url: request_uri) do |conn|
        conn.options.open_timeout = 0.5
        conn.adapter :test do |stub|
          stub.get(URI(request_uri).path) do |env|
            request_timeouts << env.request.to_h.values_at(:timeout, :open_timeout, :read_timeout, :write_timeout)
            now += 0.75
            [200, {}, '{"ok":"ASSEMBLY_EXECUTING"}']
          end
        end
      end

      with_singleton_method(Process, :clock_gettime, proc { |_clock| now }) do
        with_singleton_method(@response, :sleep, proc { |delay|
          delays << delay
          now += delay
        }) do
          with_singleton_method(Faraday, :new, proc { |**_options|
            now += 0.25
            connection
          }) do
            error = assert_raises(Transloadit::Exception::ReloadTimeout) do
              @response.reload_until_finished!(timeout: 5.0, interval: 1.0, max_interval: 8.0)
            end

            _(error).wont_be_kind_of Transloadit::Exception::ReloadLimitReached
            _(error.response).must_be_same_as @response
            _(error.timeout).must_equal 5.0
            _(error.message).must_include "5.0"
          end
        end
      end

      # Each request spends 0.25s on setup and 0.75s in the adapter.
      _(delays).must_equal [1.0, 1.5]
      _(request_timeouts).must_equal [[3.75, 0.5, 3.75, 3.75], [1.25, 0.5, 1.25, 1.25]]
      _(now).must_be :<=, 105.0
    ensure
      WebMock.reset!
    end

    it "must skip dispatch when connection setup consumes the remaining deadline" do
      WebMock.reset!
      now = 0.0
      connection = Faraday.new(url: request_uri)
      WebMock.stub_request(:get, request_uri).to_return(body: '{"ok":"ASSEMBLY_COMPLETED"}')

      with_singleton_method(Process, :clock_gettime, proc { |_clock| now }) do
        with_singleton_method(@response, :sleep, proc { |delay| now += delay }) do
          with_singleton_method(Faraday, :new, proc { |**_options|
            now += 4
            connection
          }) do
            error = assert_raises(Transloadit::Exception::ReloadTimeout) do
              @response.reload_until_finished!(timeout: 5)
            end
            _(error.timeout).must_equal 5
            _(error.response).must_be_same_as @response
          end
        end
      end

      WebMock.assert_not_requested(:any, /.*/)
    ensure
      WebMock.reset!
    end

    def with_slow_adapter(setup_time)
      now = 0.0
      calls = []
      adapter = Class.new(Faraday::Adapter) do
        define_method(:initialize) do |app|
          super(app)
          now += setup_time
        end

        define_method(:call) do |env|
          super(env)
          calls << [now, *env.request.to_h.values_at(:timeout, :open_timeout, :read_timeout, :write_timeout)]
          save_response(env, 200, '{"ok":"ASSEMBLY_COMPLETED"}', {})
        end
      end

      Faraday::Adapter.register_middleware(transloadit_slow: adapter)
      with_singleton_method(Faraday, :default_adapter, proc { :transloadit_slow }) do
        with_singleton_method(Process, :clock_gettime, proc { |_clock| now }) do
          with_singleton_method(@response, :sleep, proc { |delay| now += delay }) { yield calls }
        end
      end
    ensure
      Faraday::Adapter.unregister_middleware(:transloadit_slow)
    end

    it "must skip dispatch when lazy adapter construction exhausts the deadline" do
      with_slow_adapter(4) do |calls|
        error = assert_raises(Transloadit::Exception::ReloadTimeout) { @response.reload_until_finished!(timeout: 5) }
        _(calls).must_be_empty
        _(error.timeout).must_equal 5
        _(error.response).must_be_same_as @response
      end
    end

    it "must deduct lazy adapter construction from every timeout at dispatch" do
      with_slow_adapter(1) do |calls|
        @response.reload_until_finished!(timeout: 5)
        _(calls).must_equal [[2, 3, 3, 3, 3]]
        _(@response.completed?).must_equal true
      end
    end

    it "must raise ReloadTimeout immediately when retryIn exceeds the remaining timeout budget" do
      WebMock.reset!
      now = 50.0
      delays = []

      WebMock.stub_request(:get, request_uri).to_return(
        status: 429,
        body: '{"error":"ASSEMBLY_STATUS_FETCHING_RATE_LIMIT_REACHED","info":{"retryIn":30}}'
      )

      with_singleton_method(Process, :clock_gettime, proc { |_clock| now }) do
        with_singleton_method(@response, :sleep, proc { |delay|
          delays << delay
          now += delay
        }) do
          error = assert_raises(Transloadit::Exception::ReloadTimeout) do
            @response.reload_until_finished!(timeout: 10.0, interval: 1.0)
          end

          _(error.message).must_include "cannot wait 30 seconds"
          _(error.message).must_include "remaining 9.0 seconds"
        end
      end

      _(delays).must_equal [1.0]
      WebMock.assert_requested(:get, request_uri, times: 1)
    ensure
      WebMock.reset!
    end

    it "must raise ReloadTimeout when an in-flight request times out at the deadline" do
      WebMock.reset!
      now = 200.0
      delays = []

      WebMock.stub_request(:get, request_uri).to_return do
        now += 4.0 # request hung until transport timeout hit deadline
        raise Net::ReadTimeout.new("execution expired")
      end

      with_singleton_method(Process, :clock_gettime, proc { |_clock| now }) do
        with_singleton_method(@response, :sleep, proc { |delay|
          delays << delay
          now += delay
        }) do
          error = assert_raises(Transloadit::Exception::ReloadTimeout) do
            @response.reload_until_finished!(timeout: 5.0, interval: 1.0)
          end

          _(error.response).must_be_same_as @response
          _(error.timeout).must_equal 5.0
          _(error.cause).must_be_kind_of Transloadit::Exception::RequestFailed
        end
      end

      _(delays).must_equal [1.0]
    ensure
      WebMock.reset!
    end

    it "must propagate a transport timeout before the polling deadline" do
      WebMock.reset!
      WebMock.stub_request(:get, request_uri).to_raise(Net::ReadTimeout.new("execution expired"))

      with_singleton_method(Process, :clock_gettime, proc { |_clock| 0.0 }) do
        with_singleton_method(@response, :sleep, proc { |_delay| }) do
          assert_raises(Transloadit::Exception::RequestFailed) { @response.reload_until_finished!(timeout: 5) }
        end
      end
      WebMock.assert_requested(:get, request_uri, times: 1)
    ensure
      WebMock.reset!
    end

    it "must propagate RequestFailed for non-timeout transport errors even at the deadline" do
      WebMock.reset!
      now = 300.0

      WebMock.stub_request(:get, request_uri).to_return do
        now += 10.0
        raise Errno::ECONNREFUSED
      end

      with_singleton_method(Process, :clock_gettime, proc { |_clock| now }) do
        with_singleton_method(@response, :sleep, proc { |delay| now += delay }) do
          assert_raises(Transloadit::Exception::RequestFailed) do
            @response.reload_until_finished!(timeout: 5.0, interval: 1.0)
          end
        end
      end
    ensure
      WebMock.reset!
    end

    it "must return the completed assembly even if the final reload finishes just past the deadline" do
      WebMock.reset!
      now = 400.0

      WebMock.stub_request(:get, request_uri).to_return do
        now += 4.5 # finishes at 405.5 > deadline 405.0
        {status: 200, body: '{"ok":"ASSEMBLY_COMPLETED"}'}
      end

      with_singleton_method(Process, :clock_gettime, proc { |_clock| now }) do
        with_singleton_method(@response, :sleep, proc { |delay| now += delay }) do
          _(@response.reload_until_finished!(timeout: 5.0, interval: 1.0)).must_be_same_as @response
        end
      end

      _(@response.completed?).must_equal true
    ensure
      WebMock.reset!
    end

    it "must honor tries when both tries and timeout are given and tries is reached first" do
      WebMock.reset!
      now = 0.0
      WebMock.stub_request(:get, request_uri).to_return(
        status: 200, body: '{"ok":"ASSEMBLY_EXECUTING"}'
      )

      with_singleton_method(Process, :clock_gettime, proc { |_clock| now }) do
        with_singleton_method(@response, :sleep, proc { |delay| now += delay }) do
          assert_raises(Transloadit::Exception::ReloadLimitReached) do
            @response.reload_until_finished!(tries: 2, timeout: 60.0, interval: 1.0)
          end
        end
      end

      WebMock.assert_requested(:get, request_uri, times: 2)
    ensure
      WebMock.reset!
    end

    it "must allow timeout-only polling beyond the default tries cap when budget remains" do
      WebMock.reset!
      now = 0.0
      polls = 0
      WebMock.stub_request(:get, request_uri).to_return do
        polls += 1
        if polls > Transloadit::Response::Assembly::DEFAULT_RELOAD_TRIES
          {status: 200, body: '{"ok":"ASSEMBLY_COMPLETED"}'}
        else
          {status: 200, body: '{"ok":"ASSEMBLY_EXECUTING"}'}
        end
      end

      with_singleton_method(Process, :clock_gettime, proc { |_clock| now }) do
        with_singleton_method(@response, :sleep, proc { |delay| now += delay }) do
          _(@response.reload_until_finished!(timeout: 100.0, interval: 0.01, max_interval: 0.01))
            .must_be_same_as @response
        end
      end

      _(polls).must_equal Transloadit::Response::Assembly::DEFAULT_RELOAD_TRIES + 1
      _(@response.completed?).must_equal true
    ensure
      WebMock.reset!
    end

    it "must raise ReloadTimeout immediately when timeout is zero on an unfinished assembly" do
      WebMock.reset!
      slept = false
      with_singleton_method(@response, :sleep, proc { |_delay| slept = true }) do
        assert_raises(Transloadit::Exception::ReloadTimeout) do
          @response.reload_until_finished!(timeout: 0)
        end
      end

      _(slept).must_equal false
      WebMock.assert_not_requested(:any, /.*/)
    ensure
      WebMock.reset!
    end

    it "must validate reload_until_finished! options" do
      [
        {tries: -1},
        {tries: 1.5},
        {tries: "5"},
        {timeout: -1},
        {timeout: Float::INFINITY},
        {timeout: Float::NAN},
        {timeout: "10"},
        {interval: 0},
        {interval: -1},
        {interval: Float::INFINITY},
        {max_interval: 0},
        {max_interval: -2},
        {interval: 5, max_interval: 2}
      ].each do |invalid_options|
        assert_raises(ArgumentError, "Expected ArgumentError for #{invalid_options.inspect}") do
          @response.reload_until_finished!(invalid_options)
        end
      end
    end

    it "must propagate InvalidResponse instead of ArgumentError when reloading or canceling a malformed response" do
      malformed = Transloadit::Response.new(body: "<html>502 Bad Gateway</html>", headers: {}, status: 502)
        .extend!(Transloadit::Response::Assembly)

      reload_error = assert_raises(Transloadit::Exception::InvalidResponse) { malformed.reload! }
      _(reload_error.status).must_equal 502
      _(reload_error.raw_body).must_equal "<html>502 Bad Gateway</html>"

      cancel_error = assert_raises(Transloadit::Exception::InvalidResponse) { malformed.cancel! }
      _(cancel_error.status).must_equal 502

      # Replacing a malformed response with a valid one still succeeds.
      malformed.replace(Transloadit::Response.new(
        body: MultiJson.dump(ok: "ASSEMBLY_COMPLETED", assembly_ssl_url: request_uri),
        headers: {}, status: 200
      ))
      _(malformed.assembly_ssl_url).must_equal request_uri
      _(malformed.completed?).must_equal true
    end

    it "must raise InvalidResponse on the first poll without an Assembly status" do
      WebMock.reset!
      [
        [200, "null"], [200, "false"], [200, "[]"], [200, '"ok"'], [200, "{}"],
        [200, '{"ok":""}'], [200, '{"ok":"  "}'], [200, '{"error":false}'],
        [503, '{"message":"temporarily unavailable"}']
      ].each do |status, payload|
        response = Transloadit::Response.new(
          body: MultiJson.dump(ok: "ASSEMBLY_EXECUTING", assembly_ssl_url: request_uri),
          headers: {}, status: 200
        ).extend!(Transloadit::Response::Assembly)
        WebMock.stub_request(:get, request_uri).to_return(status: status, body: payload)

        with_singleton_method(response, :sleep, proc { |_delay| }) do
          error = assert_raises(Transloadit::Exception::InvalidResponse) do
            response.reload_until_finished!(tries: 5)
          end
          _(error.status).must_equal status
          _(error.raw_body).must_equal payload
        end

        WebMock.assert_requested(:get, request_uri, times: 1)
        WebMock.reset!
      end
    ensure
      WebMock.reset!
    end

    string_only_mapping = Class.new do
      def initialize
        @table = {}
      end

      def [](key)
        raise TypeError, "expected String key" unless key.is_a?(String)

        @table[key]
      end

      def []=(key, value)
        @table[key] = value
      end
    end
    string_only_hash = Class.new(Hash) do
      def [](key)
        raise TypeError, "expected String key" unless key.is_a?(String)

        super
      end

      def fetch(key, ...)
        raise TypeError, "expected String key" unless key.is_a?(String)

        super
      end
    end
    false_default_hash = Class.new(Hash) do
      def initialize
        super(false)
      end
    end
    default_proc_hash = Class.new(Hash) do
      def initialize
        super { "ASSEMBLY_COMPLETED" }
      end
    end

    {
      "symbolized keys" => {symbolize_keys: true},
      "a string-only mapping" => {object_class: string_only_mapping},
      "a string-only Hash" => {object_class: string_only_hash},
      "a Hash with a false default" => {object_class: false_default_hash},
      "a symbolized Hash with a default proc" => {object_class: default_proc_hash, symbolize_keys: true},
      "a Struct without retryIn" => {object_class: Struct.new(:ok, :error, :info, :message, :assembly_ssl_url)}
    }.each do |shape, options|
      it "must poll, retry and validate status with #{shape}" do
        WebMock.reset!
        adapter = MultiJson.adapter
        original_defaults = adapter.default_load_options
        original_options = adapter.load_options
        adapter.defaults(:load, options)
        adapter.load_options = nil

        response = Transloadit::Response.new(
          body: MultiJson.dump(ok: "ASSEMBLY_EXECUTING", assembly_ssl_url: request_uri),
          headers: {}, status: 200
        ).extend!(Transloadit::Response::Assembly)

        _(response.rate_limit?).must_equal false
        _(response.status_rate_limit?).must_equal false
        _(response.error?).must_equal false
        _(response.finished?).must_equal false
        info = response.body.is_a?(Struct) ? {} : {retryIn: 4}
        WebMock.stub_request(:get, request_uri).to_return(
          {status: 429, headers: {"Retry-After" => "6"},
           body: MultiJson.dump(error: "ASSEMBLY_STATUS_FETCHING_RATE_LIMIT_REACHED", info: info)},
          {status: 200, body: '{"ok":"ASSEMBLY_COMPLETED"}'}
        )
        delays = []
        with_singleton_method(response, :sleep, proc { |delay| delays << delay }) do
          _(response.reload_until_finished!(tries: 2)).must_be_same_as response
        end
        _(delays).must_equal [1.0, info.fetch(:retryIn, 6)]
        _(response.assembly_ssl_url).must_equal request_uri
        _(response.completed?).must_equal true
        _(response.finished?).must_equal true

        ["{}", '{"message":"unavailable"}'].each do |body|
          response.replace(Transloadit::Response.new(body: body, headers: {}, status: 503))
          error = assert_raises(Transloadit::Exception::InvalidResponse) { response.reload_until_finished!(tries: 0) }
          _(error.status).must_equal 503
        end
      ensure
        adapter.defaults(:load, original_defaults)
        adapter.load_options = original_options.equal?(original_defaults) ? nil : original_options
        WebMock.reset!
      end
    end

    it "must propagate unrelated lookup errors from custom mappings" do
      [NameError, TypeError].each do |failure|
        info = Object.new
        info.define_singleton_method(:[]) { |_key| raise failure, "mapping failed" }
        @response.body["info"] = info
        assert_raises(failure) { @response.wait_time }
      end
    end

    it "must start the monotonic deadline before initial lazy JSON parsing in finished?" do
      WebMock.reset!
      now = 10.0
      response = Transloadit::Response.new(
        body: MultiJson.dump(ok: "ASSEMBLY_EXECUTING", assembly_ssl_url: request_uri),
        headers: {}, status: 200
      ).extend!(Transloadit::Response::Assembly)
      original_load = Transloadit::JsonParser.method(:load)

      with_singleton_method(Process, :clock_gettime, proc { |_clock| now }) do
        with_singleton_method(Transloadit::JsonParser, :load, proc { |raw|
          now += 0.06 # simulate 60ms lazy parse consuming the entire 10ms timeout
          original_load.call(raw)
        }) do
          with_singleton_method(response, :sleep, proc { |_delay| raise "should not sleep after parse exhausted deadline" }) do
            assert_raises(Transloadit::Exception::ReloadTimeout) do
              response.reload_until_finished!(timeout: 0.01, interval: 0.001)
            end
          end
        end
      end

      WebMock.assert_not_requested(:any, /.*/)
    ensure
      WebMock.reset!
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
        "https://",
        "https://api2.jane.transloadit.com:8443/assemblies/abc",
        "https://api2.jane.transloadit.com/assemblies/abc?revision=2",
        "https://api2.jane.transloadit.com/assemblies/abc#frag",
        "https://api2.transloadit.com/",
        "https://api2.transloadit.com/assemblies",
        "https://api2.transloadit.com/assemblies/",
        "https://api2.transloadit.com/assemblies/..",
        "https://api2.transloadit.com/assemblies/abc/def",
        "https://api2.transloadit.com/assemblies/abc%2Fdef",
        "https://api2.transloadit.com/templates/abc",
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

        assert_nil unsigned.assembly_ssl_url, bad_url.inspect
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
      assert_nil response.assembly_ssl_url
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
