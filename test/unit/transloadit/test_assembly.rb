require "test_helper"

describe Transloadit::Assembly do
  before do
    @transloadit = Transloadit.new(key: "")
  end

  it "must inherit from Transloadit::ApiModel class" do
    _(Transloadit::Assembly < Transloadit::ApiModel).must_equal true
  end

  describe "when initialized" do
    before do
      @step = @transloadit.step "thumbs", "/video/thumbs"
      @redirect = "https://foo.bar/"

      @assembly = Transloadit::Assembly.new @transloadit,
        steps: @step,
        redirect_url: @redirect
    end

    it "must wrap its step in a hash" do
      _(@assembly.steps).must_equal @step.to_hash
    end

    it "must not wrap a nil step" do
      @assembly.options[:steps] = nil
      assert_nil @assembly.steps
    end

    it "must not wrap a hash step" do
      @assembly.options[:steps] = {foo: 1}
      _(@assembly.steps).must_equal({foo: 1})
    end

    it "must produce Transloadit-compatible hash output" do
      _(@assembly.to_hash).must_equal({
        auth: @transloadit.to_hash,
        steps: @assembly.steps,
        redirect_url: @redirect
      })
    end

    it "must submit files for upload" do
      VCR.use_cassette "submit_assembly" do
        response = @assembly.create! open("lib/transloadit/version.rb")
        _(response.code).must_equal 302
        _(response.headers[:location]).must_match %r{^https://foo.bar/}
      end
    end

    describe "with a secret" do
      include WebMock::API

      before do
        WebMock.reset!
        stub_request(:post, "https://api2.transloadit.com/assemblies")
          .to_return(body: '{"ok":"ASSEMBLY_COMPLETED"}')
      end

      after do
        WebMock.reset!
      end

      it "must send the signature before any file" do
        transloadit = Transloadit.new(key: "", secret: "foo")
        File.open("lib/transloadit/version.rb") do |file|
          Transloadit::Assembly.new(
            transloadit
          ).create! file

          _(file.closed?).must_equal false
        end

        assert_requested(:post, "https://api2.transloadit.com/assemblies") do |req|
          position_params = req.body.index 'name="params"'
          position_signature = req.body.index 'name="signature"'
          position_file = req.body.index 'name="file_0"'

          _(position_params).wont_be_nil
          _(position_signature).wont_be_nil
          _(position_file).wont_be_nil
          _(req.body).must_include 'filename="version.rb"'

          _(position_params < position_signature).must_equal true
          _(position_signature < position_file).must_equal true
        end
      end
    end

    describe "with additional parameters" do
      include WebMock::API

      before do
        WebMock.reset!
        stub_request(:post, "https://api2.transloadit.com/assemblies")
          .to_return(body: '{"ok":"ASSEMBLY_COMPLETED"}')
      end

      after do
        WebMock.reset!
      end

      it "must allow to send a template id along" do
        Transloadit::Assembly.new(
          @transloadit,
          template_id: "TEMPLATE_ID"
        ).create!

        assert_requested(:post, "https://api2.transloadit.com/assemblies") do |req|
          values = values_from_post_body(req.body)
          _(JSON.parse(values["params"])["template_id"]).must_equal "TEMPLATE_ID"
        end
      end

      it "must allow to send the fields hash" do
        Transloadit::Assembly.new(
          @transloadit,
          fields: {tag: "ninja-cat"}
        ).create!

        assert_requested(:post, "https://api2.transloadit.com/assemblies") do |req|
          values = values_from_post_body(req.body)
          _(values.keys).must_equal ["params"]
          _(JSON.parse(values["params"])["fields"]["tag"]).must_equal "ninja-cat"
        end
      end

      it "must allow steps through the create! method" do
        Transloadit::Assembly.new(@transloadit).create!(
          steps: @transloadit.step("thumbs", "/video/thumbs")
        )

        assert_requested(:post, "https://api2.transloadit.com/assemblies") do |req|
          values = values_from_post_body(req.body)
          _(JSON.parse(values["params"])["steps"]).must_equal({"thumbs" => {"robot" => "/video/thumbs"}})
        end
      end

      it "must allow steps passed through the create! method override steps previously set" do
        @assembly.create!(steps: @transloadit.step("resize", "/image/resize"))

        assert_requested(:post, "https://api2.transloadit.com/assemblies") do |req|
          values = values_from_post_body(req.body)
          _(JSON.parse(values["params"])["steps"]).must_equal({"resize" => {"robot" => "/image/resize"}})
        end
      end
    end

    describe 'when using the "submit!" method' do
      it "must call the create! method with the same parameters" do
        VCR.use_cassette "submit_assembly" do
          file = open("lib/transloadit/version.rb")
          create_arg = nil
          with_singleton_method(@assembly, :create!, proc { |arg|
            create_arg = arg
            nil
          }) do
            @assembly.submit!(file)
          end
          _(create_arg).must_equal file
        end
      end
    end

    describe "when rate limit is reached" do
      it "must output a warning and retry for a successful request" do
        VCR.use_cassette "rate_limit_succeed" do
          _, warning = capture_io {
            response = @assembly.create! open("lib/transloadit/version.rb")
            _(response["ok"]).must_equal "ASSEMBLY_COMPLETED"
          }
          # Dependencies may emit deprecation warnings on their first use.
          _(warning.lines.count("Rate limit reached. Waiting for 0 seconds before retrying.\n")).must_equal 1
        end
      end

      it "must retry only the number of times specified" do
        @assembly.options[:tries] = 1

        VCR.use_cassette "rate_limit_succeed" do
          error = assert_raises Transloadit::Exception::RateLimitReached do
            @assembly.create! open("lib/transloadit/version.rb")
          end

          _(error.response["error"]).must_equal "RATE_LIMIT_REACHED"
          _(error.message).must_equal "Transloadit Rate Limit Reached. Retry in 0 seconds"
        end
      end

      it "must raise RateLimitReached exception after multiple retries request" do
        VCR.use_cassette "rate_limit_fail" do
          assert_raises Transloadit::Exception::RateLimitReached do
            @assembly.create! open("lib/transloadit/version.rb")
          end
        end
      end
    end
  end

  describe "with multiple steps" do
    before do
      @encode = @transloadit.step "encode", "/video/encode"
      @thumbs = @transloadit.step "thumbs", "/video/thumbs"

      @assembly = Transloadit::Assembly.new @transloadit,
        steps: [@encode, @thumbs]
    end

    it "must wrap its steps into one hash" do
      _(@assembly.to_hash[:steps].keys).must_include @encode.name
      _(@assembly.to_hash[:steps].keys).must_include @thumbs.name
    end

    it "must not allow duplicate steps" do
      thumbs = @transloadit.step("thumbs", "/video/thumbs")
      thumbs_duplicate = @transloadit.step("thumbs", "/video/encode")
      options = {steps: [thumbs, thumbs_duplicate]}
      assert_raises ArgumentError do
        @assembly.create! open("lib/transloadit/version.rb"), **options
      end
    end
  end

  describe "with multiple hash steps" do
    it "must wrap its steps into one hash" do
      hash_1 = {encode: {robot: "/video/encode"}, resize: {robot: "/image/resize"}}
      hash_2 = {thumbs: {robot: "/video/thumbs"}}

      assembly = Transloadit::Assembly.new @transloadit,
        steps: [hash_1, hash_2]
      (hash_1.keys + hash_2.keys).each do |key|
        _(assembly.to_hash[:steps].keys).must_include key
      end
    end

    it "must not allow duplicate steps" do
      thumbs = {thumbs: {robot: "/video/thumbs"}}
      thumbs_duplicate = {thumbs: {robot: "/video/encode"}}
      assembly = Transloadit::Assembly.new @transloadit,
        steps: [thumbs, thumbs_duplicate]
      assert_raises ArgumentError do
        assembly.create! open("lib/transloadit/version.rb")
      end
    end
  end

  describe "with mixture of hashes and steps" do
    it "must wrap its steps into one hash" do
      hash = {encode: {robot: "/video/encode"}, resize: {robot: "/image/resize"}}
      step = @transloadit.step "thumbs", "/video/thumbs"

      assembly = Transloadit::Assembly.new @transloadit,
        steps: [hash, step]

      hash.keys.each do |key|
        _(assembly.to_hash[:steps].keys).must_include key
      end

      _(assembly.to_hash[:steps].keys).must_include step.name
    end

    it "must not allow duplicate steps" do
      hash = {thumbs: {robot: "/video/thumbs"}}
      step = @transloadit.step "thumbs", "/video/thumbs"

      assembly = Transloadit::Assembly.new @transloadit,
        steps: [hash, step]

      assert_raises ArgumentError do
        assembly.create! open("lib/transloadit/version.rb")
      end
    end
  end

  describe "with unsupported step class" do
    it "raises error" do
      assembly = Transloadit::Assembly.new @transloadit,
        steps: Class.new

      assert_raises ArgumentError do
        assembly.create! open("lib/transloadit/version.rb")
      end
    end
  end

  describe "with unsupported array element" do
    it "raises error" do
      assembly = Transloadit::Assembly.new @transloadit,
        steps: [Class.new]

      assert_raises ArgumentError do
        assembly.create! open("lib/transloadit/version.rb")
      end
    end
  end

  describe "using assembly API methods" do
    include WebMock::API

    before do
      WebMock.reset!
      @assembly = Transloadit::Assembly.new @transloadit
    end

    after do
      WebMock.reset!
    end

    it "must sign cancellations of created assemblies with the originating client" do
      client = Transloadit.new(key: "workspace-key", secret: "workspace-secret")
      endpoint = "https://api2-jane.transloadit.com/assemblies/assembly-id"
      status = MultiJson.dump(ok: "ASSEMBLY_EXECUTING", assembly_ssl_url: endpoint)
      stub_request(:post, "https://api2.transloadit.com/assemblies").to_return(body: status)
      stub_request(:delete, endpoint).to_return(
        body: MultiJson.dump(ok: "ASSEMBLY_CANCELED", assembly_ssl_url: endpoint)
      )

      response = client.assembly.create!
      _(response.transloadit).must_be_same_as client
      _(response.cancel!).must_be_same_as response
      _(response.canceled?).must_equal true

      assert_requested(:delete, endpoint) do |request|
        fields = URI.decode_www_form(request.body).to_h
        params = JSON.parse(fields.fetch("params"))
        _(params.dig("auth", "key")).must_equal "workspace-key"
        _(params.dig("auth", "expires")).wont_be_nil
        _(params.dig("auth", "nonce")).must_match(/\A[0-9a-f-]{36}\z/)
        expected = "sha384:" + OpenSSL::HMAC.hexdigest("SHA384", client.secret, fields.fetch("params"))
        _(fields.fetch("signature")).must_equal expected
        _(request.body).wont_include client.secret
      end
    end

    it "must keep cancellation authentication after reloading a fetched assembly" do
      client = Transloadit.new(key: "workspace-key", secret: "workspace-secret")
      endpoint = "https://api2-jane.transloadit.com/assemblies/assembly-id"
      status = MultiJson.dump(ok: "ASSEMBLY_EXECUTING", assembly_ssl_url: endpoint)
      stub_request(:get, "https://api2.transloadit.com/assemblies/assembly-id").to_return(body: status)
      stub_request(:get, endpoint).to_return(body: status)
      stub_request(:delete, endpoint).to_return(body: '{"ok":"ASSEMBLY_CANCELED"}')

      response = client.assembly.get("assembly-id")
      response.reload!
      _(response.transloadit).must_be_same_as client
      response.cancel!

      assert_requested(:delete, endpoint) do |request|
        fields = URI.decode_www_form(request.body).to_h
        _(fields.fetch("signature")).must_equal(
          "sha384:" + OpenSSL::HMAC.hexdigest("SHA384", client.secret, fields.fetch("params"))
        )
      end
    end

    it "must authenticate cancellation of replayed assemblies with fresh nonces" do
      client = Transloadit.new(key: "workspace-key", secret: "workspace-secret")
      endpoint = "https://api2-jane.transloadit.com/assemblies/replayed-id"
      status = MultiJson.dump(ok: "ASSEMBLY_REPLAYING", assembly_ssl_url: endpoint)
      stub_request(:post, "https://api2.transloadit.com/assemblies/assembly-id/replay")
        .to_return(body: status)
      nonces = []
      stub_request(:delete, endpoint).to_return do |request|
        fields = URI.decode_www_form(request.body).to_h
        nonces << JSON.parse(fields.fetch("params")).dig("auth", "nonce")
        {body: MultiJson.dump(ok: "ASSEMBLY_CANCELED", assembly_ssl_url: endpoint)}
      end

      response = client.assembly.replay("assembly-id")
      response.cancel!
      response.cancel!

      _(response.transloadit).must_be_same_as client
      _(nonces.length).must_equal 2
      _(nonces.uniq.length).must_equal 2
    end

    it "must raise InvalidResponse when a signed cancellation returns invalid JSON" do
      client = Transloadit.new(key: "workspace-key", secret: "workspace-secret")
      endpoint = "https://api2-jane.transloadit.com/assemblies/assembly-id"
      status = MultiJson.dump(ok: "ASSEMBLY_EXECUTING", assembly_ssl_url: endpoint)
      stub_request(:get, "https://api2.transloadit.com/assemblies/assembly-id").to_return(body: status)
      stub_request(:delete, endpoint).to_return(
        {status: 502, body: "<html>upstream failure</html>"},
        {status: 200, body: '{"ok":"ASSEMBLY_CANCELED"}'}
      )

      response = client.assembly.get("assembly-id")
      _(response.executing?).must_equal true
      response.cancel!

      error = assert_raises(Transloadit::Exception::InvalidResponse) { response.canceled? }
      _(error.status).must_equal 502
      _(error.message).wont_include "upstream failure"

      # The retained status URL and client still allow a signed retry.
      response.cancel!
      _(response.canceled?).must_equal true
      assert_requested(:delete, endpoint, times: 2) do |request|
        fields = URI.decode_www_form(request.body).to_h
        _(fields.fetch("signature")).must_equal(
          "sha384:" + OpenSSL::HMAC.hexdigest("SHA384", client.secret, fields.fetch("params"))
        )
      end
    end

    it "must include the client key without a signature when no secret was configured" do
      endpoint = "https://api2-jane.transloadit.com/assemblies/assembly-id"
      status = MultiJson.dump(ok: "ASSEMBLY_EXECUTING", assembly_ssl_url: endpoint)
      stub_request(:get, "https://api2.transloadit.com/assemblies/assembly-id").to_return(body: status)
      stub_request(:delete, endpoint).to_return(body: '{"ok":"ASSEMBLY_CANCELED"}')

      @assembly.get("assembly-id").cancel!

      assert_requested(:delete, endpoint) do |request|
        fields = URI.decode_www_form(request.body).to_h
        _(JSON.parse(fields.fetch("params"))).must_equal({"auth" => {"key" => ""}})
        _(fields).wont_include "signature"
      end
    end

    describe "when fetching all assemblies" do
      it "must perform GET request to /assemblies" do
        stub = stub_request(:get, "https://api2.transloadit.com/assemblies?params=%7B%22auth%22:%7B%22key%22:%22%22%7D%7D")
        @assembly.list

        assert_requested(stub)
      end

      it "must return a list of items" do
        VCR.use_cassette "fetch_assemblies" do
          response = @assembly.list

          _(response["items"]).must_equal []
          _(response["count"]).must_equal 0
        end
      end
    end

    describe "when fetching single assembly" do
      it "must perform GET request to /assemblies/[id]" do
        stub = stub_request(:get, "https://api2.transloadit.com/assemblies/76fe5df1c93a0a530f3e583805cf98b4")
        @assembly.get "76fe5df1c93a0a530f3e583805cf98b4"

        assert_requested(stub)
      end

      it "must get assembly with specified id" do
        VCR.use_cassette "fetch_assembly_ok" do
          response = @assembly.get "76fe5df1c93a0a530f3e583805cf98b4"
          _(response["assembly_id"]).must_equal "76fe5df1c93a0a530f3e583805cf98b4"
        end
      end
    end

    describe "when fetching assembly notifications" do
      it "must perform GET request to /assembly_notifications" do
        stub = stub_request(
          :get,
          "https://api2.transloadit.com/assembly_notifications?params=%7B%22auth%22:%7B%22key%22:%22%22%7D%7D"
        )
        @assembly.get_notifications

        assert_requested(stub)
      end

      it "must return a list of items" do
        VCR.use_cassette "fetch_assembly_notifications" do
          response = @assembly.get_notifications

          _(response["items"]).must_equal []
          _(response["count"]).must_equal 0
        end
      end
    end

    describe "when replaying assembly" do
      it "must perform POST request to assemblies/[id]/replay" do
        VCR.use_cassette "replay_assembly" do
          response = @assembly.replay "55c965a063a311e6ba2d379ef10b28f7"

          _(response["ok"]).must_equal "ASSEMBLY_REPLAYING"
          _(response["assembly_id"]).must_equal "b8590300650211e6b826d727b2cfd9ce"
        end
      end
    end

    describe "when replaying assembly notification" do
      it "must replay notification of specified assembly" do
        VCR.use_cassette "replay_assembly_notification" do
          response = @assembly.replay_notification "2ea5d21063ad11e6bc93e53395ce4e7d"

          _(response["ok"]).must_equal "ASSEMBLY_NOTIFICATION_REPLAYED"
          _(response["assembly_id"]).must_equal "2ea5d21063ad11e6bc93e53395ce4e7d"
        end
      end
    end
  end
end
