require "test_helper"

describe "Check request URLs" do
  id = "76fe5df1c93a0a530f3e583805cf98b4"
  path = "/assemblies/#{id}"
  api = "https://api2.transloadit.com"

  after { Transloadit::Request.reset_trusted_hosts! }

  def with_api_endpoint(url)
    original = Transloadit::Request::API_ENDPOINT
    replace_api_endpoint(URI.parse(url))
    yield
  ensure
    replace_api_endpoint(original)
  end

  def replace_api_endpoint(uri)
    Transloadit::Request.send(:remove_const, :API_ENDPOINT)
    Transloadit::Request.const_set(:API_ENDPOINT, uri)
  end

  # A response that the API returned, with the given Assembly URL.
  build = lambda do |url|
    Transloadit::Response.new(
      body: MultiJson.dump(ok: "ASSEMBLY_EXECUTING", assembly_ssl_url: url), headers: {}, status: 200
    ).extend!(Transloadit::Response::Assembly)
  end

  {
    "reload!" => ["GET", ->(response) { response.reload! }],
    "cancel!" => ["DELETE", ->(response) { response.cancel! }]
  }.each do |name, (verb, call)|
    describe name do
      it "requests Transloadit API hosts over HTTPS" do
        {
          "api2" => "api2",
          "api2-jane" => "api2-jane",
          "api2-jane-2" => "api2-jane-2",
          "api2.jane" => "api2-jane",
          "api2.jane-2" => "api2-jane-2"
        }.each do |host, requested_host|
          %w[http https].each do |scheme|
            targets = request_targets { call.call(build.call("#{scheme}://#{host}.transloadit.com#{path}")) }
            _(targets).must_equal [[verb, path, "https://#{requested_host}.transloadit.com"]]
          end
        end
      end

      it "requests the host of a replaced API_ENDPOINT with its scheme" do
        {
          "http://localhost/" => %w[http://localhost https://localhost],
          "http://localhost:3000/" => %w[http://localhost http://localhost:3000],
          "https://api2.example.test/" => %w[http://api2.example.test https://api2.example.test]
        }.each do |endpoint, origins|
          with_api_endpoint(endpoint) do
            origins.each do |origin|
              targets = request_targets { call.call(build.call(origin + path)) }
              _(targets).must_equal [[verb, path, endpoint[%r{\Ahttps?://[^/:]+}]]]
            end
            targets = request_targets { call.call(build.call("https://api2.jane.transloadit.com#{path}")) }
            _(targets).must_equal [[verb, path, "https://api2-jane.transloadit.com"]]
          end
        end
      end

      it "rejects other URLs of a replaced API_ENDPOINT before sending a request" do
        with_api_endpoint("https://api2.example.test/") do
          [
            "https://example.test#{path}",
            "https://api2xexample.test#{path}",
            "https://api2.example.test.example.org#{path}",
            "https://api2.example.test:8443#{path}",
            "https://user@api2.example.test#{path}",
            "https://api2.example.test#{path}\n",
            "https://api2.example.test/templates/#{id}"
          ].each do |url|
            targets = request_targets { assert_raises(ArgumentError, url.inspect) { call.call(build.call(url)) } }
            _(targets).must_be_empty
          end
        end
      end

      it "rejects other URLs before sending a request" do
        [
          nil,
          "",
          123,
          path,
          "//api2.transloadit.com#{path}",
          "ftp://api2.transloadit.com#{path}",
          "https://example.test#{path}",
          "https://transloadit.com#{path}",
          "https://www.transloadit.com#{path}",
          "https://api2x.transloadit.com#{path}",
          "https://api2.a.b.transloadit.com#{path}",
          "https://API2.transloadit.com#{path}",
          "https://api2.transloadit.com.#{path}",
          "https://api2.transloadit.com.example.test#{path}",
          "https://api2.transloadit.com@example.test#{path}",
          "https://user@api2.transloadit.com#{path}",
          "https://@api2.transloadit.com#{path}",
          "https://api2.transloadit.com:443#{path}",
          "https://api2.transloadit.com:8443#{path}",
          "#{api}#{path}?a=b",
          "#{api}#{path}#a",
          "#{api}#{path}/",
          "#{api}#{path}/replay",
          "#{api}#{path}\n",
          "\n#{api}#{path}",
          "x\n#{api}#{path}",
          "#{api}#{path}a",
          "#{api}#{path.chop}",
          "#{api}/assemblies/#{id.upcase}",
          "#{api}/assemblies/../assemblies/#{id}",
          "#{api}/#{path}",
          "#{api}\\#{path}",
          "#{api}/templates/#{id}",
          "#{api}/assemblies"
        ].each do |url|
          targets = request_targets { assert_raises(ArgumentError, url.inspect) { call.call(build.call(url)) } }
          _(targets).must_be_empty
        end
      end

      it "requests hosts added to trusted_hosts, with their port" do
        Transloadit::Request.trusted_hosts += ["api2.example.test", "api2.example.test:8443", "api2.a.b.transloadit.com"]
        ["https://api2.example.test", "https://api2.example.test:8443", "https://api2.a.b.transloadit.com"].each do |origin|
          _(request_targets { call.call(build.call(origin + path)) }).must_equal [[verb, path, origin]]
        end
        [
          "http://api2.example.test#{path}",
          "http://api2.example.test:8443#{path}",
          "https://api2.example.test:8444#{path}",
          "https://sub.api2.example.test#{path}",
          "https://user@api2.example.test#{path}",
          "https://api2.example.test@example.org#{path}",
          "https://api2.example.test\n#{path}",
          "https://api2.example.test#{path}\n",
          "https://api2.example.test#{path}?a=b",
          "https://api2.example.test/templates/#{id}",
          "https://api2.c.d.transloadit.com#{path}"
        ].each do |url|
          targets = request_targets { assert_raises(ArgumentError, url.inspect) { call.call(build.call(url)) } }
          _(targets).must_be_empty
        end
      end

      it "requests only the hosts in a replaced list of trusted_hosts" do
        url = "https://api2.jane.transloadit.com#{path}"
        ["api2.jane.transloadit.com", "api2-jane.transloadit.com"].each do |host|
          Transloadit::Request.trusted_hosts = [host]
          _(request_targets { call.call(build.call(url)) }).must_equal [[verb, path, "https://api2-jane.transloadit.com"]]
          _(request_targets { assert_raises(ArgumentError) { call.call(build.call(api + path)) } }).must_be_empty
        end
      end

      it "does not follow redirects" do
        WebMock.reset!
        redirect = "https://api2-jane.transloadit.com#{path}"
        WebMock.stub_request(:any, api + path)
          .to_return(status: 302, headers: {"Location" => redirect}, body: "{}")

        _(call.call(build.call(api + path)).status).must_equal 302
        WebMock::API.assert_not_requested(:any, redirect)
      ensure
        WebMock.reset!
      end
    end
  end

  %w[get post put delete].each do |method|
    describe "a signed #{method}" do
      params = {params: {a: "b"}}

      it "requests subdomains of transloadit.com over HTTPS" do
        [
          "https://api2.transloadit.com", "https://api2-jane.transloadit.com",
          "https://api2.jane.transloadit.com", "https://API2.Transloadit.COM"
        ].each do |origin|
          targets = request_targets { Transloadit::Request.new("#{origin}/a", "secret").public_send(method, params) }
          _(targets).must_equal [[method.upcase, "/a", origin]]
        end
        targets = request_targets { Transloadit::Request.new("#{api}:443/a", "secret").public_send(method, params) }
        _(targets).must_equal [[method.upcase, "/a", api]]
      end

      it "requests relative paths" do
        ["/a", "a"].each do |relative|
          targets = request_targets { Transloadit::Request.new(relative, "secret").public_send(method, params) }
          _(targets).must_equal [[method.upcase, "/a", api]]
        end
      end

      it "requests the scheme and host of a replaced API_ENDPOINT" do
        with_api_endpoint("http://localhost:3000/") do
          ["/a", "http://localhost/a", "http://localhost:3000/a"].each do |url|
            targets = request_targets { Transloadit::Request.new(url, "secret").public_send(method, params) }
            _(targets).must_equal [[method.upcase, "/a", "http://localhost"]]
          end
          ["https://localhost/a", "http://localhost:3001/a", "http://user@localhost/a", "http://localhost.test/a"].each do |url|
            targets = request_targets do
              assert_raises(ArgumentError, url) { Transloadit::Request.new(url, "secret").public_send(method, params) }
            end
            _(targets).must_be_empty
          end
        end
      end

      it "rejects other URLs before sending a request" do
        [
          "http://api2.transloadit.com/a",
          "ftp://api2.transloadit.com/a",
          "//api2.transloadit.com/a",
          "//example.test/a",
          "https://example.test/a",
          "https://EXAMPLE.TEST/a",
          "https://transloadit.com/a",
          "https://nottransloadit.com/a",
          "https://transloadit.com.example.test/a",
          "https://api2.transloadit.com./a",
          "https://api2.transloadit.com@example.test/",
          "https://api2.transloadit.com:443@example.test/",
          "https://user:password@api2.transloadit.com/a",
          "https://api2.transloadit.com:8443/a",
          "https://example.test/#.transloadit.com",
          "https://example.test?.transloadit.com",
          "https://api2.transloadit.com//example.test/a",
          "https:////example.test/a",
          "////example.test/a"
        ].each do |url|
          targets = request_targets do
            assert_raises(ArgumentError, url) { Transloadit::Request.new(url, "secret").public_send(method, params) }
          end
          _(targets).must_be_empty
        end
      end

      it "rejects URLs that cannot be parsed, as before" do
        ["#{api}\n.example.test/a", "#{api}/a\n", "https://example.test\n.transloadit.com/a", "#{api}\\@example.test/"].each do |url|
          targets = request_targets do
            assert_raises(URI::InvalidURIError, url) { Transloadit::Request.new(url, "secret").public_send(method, params) }
          end
          _(targets).must_be_empty
        end
      end

      it "requests hosts added to trusted_hosts, with their port" do
        call = ->(url, **options) { Transloadit::Request.new(url, "secret", **options).public_send(method, params) }
        hosts = ["api2.example.test", "api2.example.test:8443"]
        accepted = ["https://api2.example.test", "https://api2.example.test:8443"]
        rejected = [
          "http://api2.example.test/a", "https://api2.example.test:8444/a", "https://sub.api2.example.test/a",
          "https://user@api2.example.test/a", "https://api2.example.test//example.org/a"
        ]

        [[{trusted_hosts: hosts}, nil], [{}, hosts]].each do |options, global|
          Transloadit::Request.trusted_hosts = global if global
          accepted.each do |origin|
            _(request_targets { call.call("#{origin}/a", **options) }).must_equal [[method.upcase, "/a", origin]]
          end
          (rejected + ["#{api}/a"]).each do |url|
            targets = request_targets { assert_raises(ArgumentError, url) { call.call(url, **options) } }
            _(targets).must_be_empty
          end
          _(request_targets { call.call("/a", **options) }).must_equal [[method.upcase, "/a", api]]
        end
      end

      it "checks a secret that was set later" do
        request = Transloadit::Request.new("https://example.test/a")
        request.secret = "secret"
        _(request_targets { assert_raises(ArgumentError) { request.public_send(method, params) } }).must_be_empty
      end

      it "does not follow redirects" do
        WebMock.reset!
        WebMock.stub_request(:any, /\A#{Regexp.escape(api)}/)
          .to_return(status: 307, headers: {"Location" => "https://example.test/a"}, body: "{}")

        _(Transloadit::Request.new("#{api}/a", "secret").public_send(method, params).status).must_equal 307
        WebMock::API.assert_not_requested(:any, /example\.test/)
      ensure
        WebMock.reset!
      end
    end

    it "keeps an unsigned #{method} to any full URL" do
      ["http://example.test", "https://example.test"].each do |origin|
        [nil, ""].each do |secret|
          targets = request_targets { Transloadit::Request.new("#{origin}/a", secret).public_send(method, {params: {}}) }
          _(targets).must_equal [[method.upcase, "/a", origin]]
        end
      end
    end
  end

  describe "trusted_hosts" do
    it "isolates trusted_hosts configuration from mutation and restores defaults" do
      hosts = ["api2.example.test"]
      Transloadit::Request.trusted_hosts = hosts
      hosts << "other.example"

      _(Transloadit::Request.trusted_hosts).must_equal ["api2.example.test"]
      assert_raises(FrozenError) { Transloadit::Request.trusted_hosts << "other.example" }
      assert_raises(ArgumentError) { Transloadit::Request.new("https://other.example/assemblies", "secret").get }

      Transloadit::Request.reset_trusted_hosts!
      _(Transloadit::Request.trusted_hosts).must_equal Transloadit::Request::DEFAULT_TRUSTED_HOSTS
      assert_raises(ArgumentError) { Transloadit::Request.new("https://api2.example.test/assemblies", "secret").get }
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

    it "freezes default trusted host strings and materializes lazy enumerables eagerly" do
      assert_raises(FrozenError) { Transloadit::Request::DEFAULT_TRUSTED_HOSTS.first.replace("other.example") }

      Transloadit::Request.trusted_hosts = ["api2.example.test"]
      assert_raises(ArgumentError) do
        Transloadit::Request.trusted_hosts = ["invalid*"].lazy
      end
      _(Transloadit::Request.trusted_hosts).must_equal ["api2.example.test"]

      source = ["api2.example.test"]
      Transloadit::Request.trusted_hosts = source.lazy
      source << "other.example"
      _(Transloadit::Request.trusted_hosts).must_equal ["api2.example.test"]
      assert_raises(ArgumentError) { Transloadit::Request.new("https://other.example/assemblies", "secret").get }
    end

    it "inherits parent trusted_hosts in Request subclasses unless overridden" do
      subclass = Class.new(Transloadit::Request)
      Transloadit::Request.trusted_hosts = ["api2.example.test"]

      _(subclass.trusted_hosts).must_equal ["api2.example.test"]
      assert_raises(ArgumentError) { subclass.new("https://api2.transloadit.com/assemblies", "secret").get }

      subclass.trusted_hosts = ["sub.example.test"]
      _(subclass.trusted_hosts).must_equal ["sub.example.test"]
      _(Transloadit::Request.trusted_hosts).must_equal ["api2.example.test"]

      subclass.reset_trusted_hosts!
      _(subclass.trusted_hosts).must_equal ["api2.example.test"]
    end
  end
end
