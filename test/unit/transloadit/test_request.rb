require "test_helper"
require "multi_json"
require "rbconfig"
require "tmpdir"

describe Transloadit::Request do
  it "must allow initialization" do
    request = Transloadit::Request.new "/"
    _(request).must_be_kind_of Transloadit::Request
  end

  describe "when performing a GET" do
    before do
      @request = Transloadit::Request.new "/"
    end

    it "must inspect to the API URL" do
      _(@request.inspect).must_equal @request.url.to_s.inspect
    end

    it "must perform a GET against the resource" do
      VCR.use_cassette "fetch_root" do
        _(@request.get(params: {foo: "bar"})["ok"])
          .must_equal "SERVER_ROOT"
      end
    end

    describe "with secret" do
      before do
        @request.secret = "tehsupersecrettoken"
      end

      it "must inspect to the API URL" do
        _(@request.inspect).must_equal @request.url.to_s.inspect
      end

      it "must perform a GET against the resource" do
        VCR.use_cassette "fetch_root" do
          _(@request.get(params: {foo: "bar"})["ok"])
            .must_equal "SERVER_ROOT"
        end
      end
    end
  end

  describe "when performing a POST" do
    it "must perform a POST against the resource" do
      @request = Transloadit::Request.new("assemblies", "secret")

      VCR.use_cassette "post_assembly" do
        _(@request.post(params: {
          auth: {key: "",
                 expires: (Time.now + 10).utc.strftime("%Y/%m/%d %H:%M:%S+00:00")},
          steps: {encode: {robot: "/video/encode"}}
        })["ok"]).must_equal "ASSEMBLY_COMPLETED"
      end
    end
  end

  describe "when performing a PUT" do
    it "must perform a PUT against the resource" do
      @request = Transloadit::Request.new("templates/55c965a063a311e6ba2d379ef10b28f7", "secret")
      VCR.use_cassette "update_template" do
        _(@request.put(params: {
          name: "foo",
          template: {key: "value"}
        })["ok"]).must_equal "TEMPLATE_UPDATED"
      end
    end
  end

  describe "when performing a DELETE" do
    it "must perform a DELETE against the resource" do
      @request = Transloadit::Request.new("templates/55c965a063a311e6ba2d379ef10b28f7", "secret")

      VCR.use_cassette "delete_template" do
        _(@request.delete["ok"]).must_equal "TEMPLATE_DELETED"
      end
    end
  end

  describe "URL and trusted-host validation" do
    include WebMock::API

    before do
      WebMock.reset!
      @original_trusted_hosts = Transloadit::Request.trusted_hosts
    end

    after do
      Transloadit::Request.trusted_hosts = @original_trusted_hosts
      WebMock.reset!
    end

    it "allows relative paths and resolves them against the default API endpoint" do
      ["/", "/assemblies", "assemblies", "templates/123", "bill/2026-01"].each do |path|
        expected_path = path.start_with?("/") ? path : "/#{path}"
        stub_request(:get, "https://api2.transloadit.com#{expected_path}")
          .to_return(status: 200, body: '{"ok":"OK"}')

        response = Transloadit::Request.new(path).get
        _(response["ok"]).must_equal "OK"
      end
    end

    it "allows production HTTPS Transloadit hosts including multiple subdomain levels" do
      [
        "https://api2.transloadit.com/assemblies/123",
        "https://api2-jane.transloadit.com/assemblies/123",
        "https://api2.jane.transloadit.com/assemblies/123",
        "https://api2-jane.eu-west-1.transloadit.com/assemblies/123",
        "HTTPS://API2-JANE.TRANSLOADIT.COM/assemblies/123",
        "https://api2.transloadit.com:443/assemblies/123"
      ].each do |endpoint|
        normalized = endpoint.sub(/\AHTTPS:/i, "https:").sub(%r{://[^/]+}) { |match| match.downcase.sub(/:443\z/, "") }
        stub_request(:get, normalized).to_return(status: 200, body: '{"ok":"ASSEMBLY_COMPLETED"}')

        response = Transloadit::Request.new(endpoint).get
        _(response["ok"]).must_equal "ASSEMBLY_COMPLETED"
      end
    end

    it "rejects plain HTTP and non-HTTPS schemes before making any request" do
      [
        "http://api2.transloadit.com/assemblies",
        "http://api2-jane.transloadit.com/assemblies/123",
        "ftp://api2.transloadit.com/assemblies",
        "//api2.transloadit.com/assemblies",
        "//evil.example/assemblies",
        "///evil.example/assemblies",
        "////evil.example/assemblies",
        "javascript:alert(1)",
        "file:///etc/passwd",
        "https:api2.transloadit.com/assemblies",
        "https:/assemblies/123"
      ].each do |endpoint|
        assert_raises(ArgumentError, "Expected #{endpoint.inspect} to be rejected") do
          Transloadit::Request.new(endpoint, "secret")
        end
      end

      assert_not_requested(:any, /.*/)
    end

    it "rejects plain HTTP even for explicitly configured trusted hosts" do
      Transloadit::Request.trusted_hosts = @original_trusted_hosts + ["api2.example.test"]

      assert_raises(ArgumentError) do
        Transloadit::Request.new("http://api2.example.test/assemblies", "secret")
      end

      assert_not_requested(:any, /.*/)
    end

    it "rejects untrusted hosts, apex domains, lookalike suffixes, and opt-in dev domains by default" do
      [
        "https://evil.example/assemblies",
        "https://transloadit.com/assemblies",
        "https://eviltransloadit.com/assemblies",
        "https://not-transloadit.com/assemblies",
        "https://api2.transloadit.com.evil.example/assemblies",
        "https://api2.transloadit.dev/assemblies",
        "https://api2.transloadit.work/assemblies",
        "https://api2.example.test/assemblies",
        "https://api2.transloadit.com:8443/assemblies",
        "https://127.0.0.1/assemblies",
        "https://[::1]/assemblies"
      ].each do |endpoint|
        assert_raises(ArgumentError, "Expected #{endpoint.inspect} to be rejected") do
          Transloadit::Request.new(endpoint, "secret")
        end
      end

      assert_not_requested(:any, /.*/)
    end

    it "rejects blank, malformed, hostless, and userinfo URLs" do
      [
        nil,
        "",
        "   ",
        "https:///assemblies/123",
        "https://:443/assemblies/123",
        "https://.transloadit.com/assemblies/123",
        "https://api2..transloadit.com/assemblies/123",
        "https://api2.transloadit.com./assemblies/123",
        "https://user:pass@api2.transloadit.com/assemblies/123",
        "https://@api2.transloadit.com/assemblies/123",
        "https://:@api2.transloadit.com/assemblies/123",
        "https://api2.transloadit.com//assemblies/123",
        "https://api2.transloadit.com\\@evil.example/assemblies",
        "https://api2.transloadit.com/assemblies".encode("UTF-16LE"),
        "//evil.example/assemblies".encode("UTF-16LE"),
        "mailto:hello",
        "not a valid url ://"
      ].each do |endpoint|
        assert_raises(ArgumentError, "Expected #{endpoint.inspect} to be rejected") do
          Transloadit::Request.new(endpoint, "secret")
        end
      end

      assert_not_requested(:any, /.*/)
    end

    it "allows explicitly configured custom endpoints and development domains" do
      Transloadit::Request.trusted_hosts = Transloadit::Request::DEFAULT_TRUSTED_HOSTS + [
        "*.transloadit.dev",
        "*.transloadit.work",
        "api2.example.test",
        "api2.example.test:8443"
      ]

      [
        "https://api2.transloadit.dev/assemblies/123",
        "https://api2-jane.eu-west-1.transloadit.work/assemblies/123",
        "https://api2.example.test/assemblies/123",
        "https://api2.example.test:8443/assemblies/123"
      ].each do |endpoint|
        stub_request(:get, endpoint).to_return(status: 200, body: '{"ok":"OK"}')
        response = Transloadit::Request.new(endpoint).get
        _(response["ok"]).must_equal "OK"
      end

      # Exact custom hosts must not admit subdomains or unconfigured ports.
      assert_raises(ArgumentError) { Transloadit::Request.new("https://sub.api2.example.test/assemblies") }
      assert_raises(ArgumentError) { Transloadit::Request.new("https://api2.example.test:9443/assemblies") }
      # Wildcard dev domains still reject apex and lookalike hosts.
      assert_raises(ArgumentError) { Transloadit::Request.new("https://transloadit.dev/assemblies") }
      assert_raises(ArgumentError) { Transloadit::Request.new("https://eviltransloadit.dev/assemblies") }
    end

    it "supports per-request trusted_hosts without changing global configuration" do
      endpoint = "https://custom.example.test/assemblies/123"
      stub_request(:get, endpoint).to_return(status: 200, body: '{"ok":"OK"}')

      hosts = ["custom.example.test"]
      request = Transloadit::Request.new(URI.parse(endpoint), "secret", trusted_hosts: hosts)
      hosts << "evil.example"
      response = request.get
      _(response["ok"]).must_equal "OK"
      _(Transloadit::Request.trusted_hosts).must_equal Transloadit::Request::DEFAULT_TRUSTED_HOSTS
      assert_raises(ArgumentError) { Transloadit::Request.new(endpoint, "secret") }
      assert_raises(ArgumentError) { Transloadit::Request.new(URI.parse("http://api2.transloadit.com/assemblies")) }
    end

    it "isolates trusted_hosts configuration from mutation and restores defaults" do
      hosts = ["api2.example.test"]
      Transloadit::Request.trusted_hosts = hosts
      hosts << "evil.example"

      _(Transloadit::Request.trusted_hosts).must_equal ["api2.example.test"]
      assert_raises(FrozenError) { Transloadit::Request.trusted_hosts << "evil.example" }
      assert_raises(ArgumentError) { Transloadit::Request.new("https://evil.example/assemblies") }

      Transloadit::Request.reset_trusted_hosts!
      _(Transloadit::Request.trusted_hosts).must_equal Transloadit::Request::DEFAULT_TRUSTED_HOSTS
      assert_raises(ArgumentError) { Transloadit::Request.new("https://api2.example.test/assemblies") }
    end

    it "rejects invalid trusted_hosts configurations without clobbering existing settings" do
      Transloadit::Request.trusted_hosts = ["api2.example.test"]

      [
        nil,
        "api2.example.test",
        {},
        [""],
        ["*"],
        ["*."],
        ["*.com"],
        ["*.0.0.1"],
        ["*transloadit.com"],
        [".transloadit.com"],
        ["api2.*.transloadit.com"],
        ["api2..example.test"],
        ["api2.example.test."],
        ["https://api2.example.test"],
        ["api2.example.test/assemblies"],
        ["api2.example.test:0"],
        ["api2.example.test:0443"],
        ["api2.example.test:99999"],
        ["api2.example.test:abc"],
        [123]
      ].each do |invalid_config|
        assert_raises(ArgumentError, "Expected #{invalid_config.inspect} to be rejected") do
          Transloadit::Request.trusted_hosts = invalid_config
        end
      end

      _(Transloadit::Request.trusted_hosts).must_equal ["api2.example.test"]
    end

    it "deep-freezes request.url so in-place mutations fail immediately" do
      endpoint = "https://api2.transloadit.com/assemblies/123"
      stub_request(:get, endpoint).to_return(status: 200, body: '{"ok":"OK"}')

      request = Transloadit::Request.new(endpoint)
      assert_raises(FrozenError) { request.url.scheme = "http" }
      assert_raises(FrozenError) { request.url.host = "evil.example" }
      assert_raises(FrozenError) { request.url.path = "/other" }
      assert_raises(FrozenError) { request.url.host.replace("evil.example") }
      assert_raises(FrozenError) { request.url.path.replace("/other") }

      _(request.url.to_s).must_equal endpoint
      response = request.get
      _(response["ok"]).must_equal "OK"
      assert_requested(:get, endpoint)
    end

    it "freezes default trusted host strings and materializes lazy enumerables eagerly" do
      assert_raises(FrozenError) { Transloadit::Request::DEFAULT_TRUSTED_HOSTS.first.replace("evil.example") }

      Transloadit::Request.trusted_hosts = ["api2.example.test"]
      assert_raises(ArgumentError) do
        Transloadit::Request.trusted_hosts = ["invalid*"].lazy
      end
      _(Transloadit::Request.trusted_hosts).must_equal ["api2.example.test"]

      source = ["api2.example.test"]
      Transloadit::Request.trusted_hosts = source.lazy
      source << "evil.example"
      _(Transloadit::Request.trusted_hosts).must_equal ["api2.example.test"]
      assert_raises(ArgumentError) { Transloadit::Request.new("https://evil.example/assemblies") }
    end

    it "inherits parent trusted_hosts in Request subclasses unless overridden" do
      subclass = Class.new(Transloadit::Request)
      Transloadit::Request.trusted_hosts = ["api2.example.test"]

      _(subclass.trusted_hosts).must_equal ["api2.example.test"]
      assert_raises(ArgumentError) { subclass.new("https://api2.transloadit.com/assemblies") }
      _(subclass.new("https://api2.example.test/assemblies").url.host).must_equal "api2.example.test"

      subclass.trusted_hosts = ["sub.example.test"]
      _(subclass.trusted_hosts).must_equal ["sub.example.test"]
      _(Transloadit::Request.trusted_hosts).must_equal ["api2.example.test"]

      subclass.reset_trusted_hosts!
      _(subclass.trusted_hosts).must_equal ["api2.example.test"]
    end

    it "accepts Addressable::URI and relative Pathname objects and validates them like strings" do
      endpoint = "https://api2.transloadit.com/assemblies/123"
      stub_request(:get, endpoint).to_return(status: 200, body: '{"ok":"OK"}')
      stub_request(:get, "https://api2.transloadit.com/assemblies").to_return(status: 200, body: '{"ok":"OK"}')

      response = Transloadit::Request.new(Addressable::URI.parse(endpoint)).get
      _(response["ok"]).must_equal "OK"
      _(Transloadit::Request.new(Pathname.new("assemblies")).get["ok"]).must_equal "OK"
      assert_raises(ArgumentError) { Transloadit::Request.new(Addressable::URI.parse("http://api2.transloadit.com/assemblies")) }
      assert_raises(ArgumentError) { Transloadit::Request.new(Addressable::URI.parse("https://evil.example/assemblies")) }
      assert_raises(ArgumentError) { Transloadit::Request.new(Pathname.new("//evil.example/assemblies")) }
    end
  end

  it "loads request when URI was not previously required" do
    lib_path = File.expand_path("../../../lib", __dir__)

    Dir.mktmpdir do |stub_dir|
      File.write(File.join(stub_dir, "multi_json.rb"), <<~RUBY)
        require "json"

        module MultiJson
          def self.dump(value)
            JSON.dump(value)
          end

          def self.load(json)
            JSON.parse(json)
          end
        end
      RUBY

      script = <<~RUBY
        $LOAD_PATH.unshift #{stub_dir.inspect}
        $LOAD_PATH.unshift #{lib_path.inspect}

        begin
          require "transloadit/request"
          Transloadit::Request.new("/")
          raise "RestClient was loaded" if defined?(RestClient)
        rescue StandardError => e
          warn e.full_message
          exit 1
        end
      RUBY

      stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-e", script)
      error_output = stderr.empty? ? stdout : stderr
      assert status.success?, "Expected transloadit/request to load without NameError, got: #{error_output}"
    end
  end
end

describe "signature parity" do
  it "matches transloadit CLI sig output" do
    skip "Parity testing not enabled" unless ENV["TEST_NODE_PARITY"] == "1"

    expires = "2025-01-02T00:00:00.000Z"
    params = {
      auth: {key: "cli-key", expires: expires},
      steps: {encode: {robot: "/video/encode"}}
    }

    cli_result = run_transloadit_sig(params, key: "cli-key", secret: "cli-secret", algorithm: "sha384")
    refute_nil cli_result

    cli_params_json = cli_result["params"]
    request = Transloadit::Request.new("/", "cli-secret")
    ruby_signature = request.send(:signature, cli_params_json)

    assert_equal cli_result["signature"], ruby_signature

    cli_params = JSON.parse(cli_params_json)
    assert_equal "cli-key", cli_params.dig("auth", "key")
    assert_equal expires, cli_params.dig("auth", "expires")
    assert_equal "/video/encode", cli_params.dig("steps", "encode", "robot")
  end
end
