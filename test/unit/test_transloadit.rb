require "test_helper"
require "stringio"

describe Transloadit do
  before do
    @key = "a"
    @secret = "b"
    @duration = 10
    @max_size = 100
  end

  describe "browser Assembly signing" do
    before do
      @client = Transloadit.new(key: "workspace-key", secret: "signing-secret", duration: 300, max_size: 1024)
      @options = {
        template_id: "template-id",
        notify_url: "https://example.test/notify",
        fields: {upload_id: "upload-id"},
        expires: "2030-01-02T03:04:05Z",
        nonce: "upload-nonce"
      }
    end

    it "must return the exact JSON and its prefixed SHA-384 HMAC" do
      signed = @client.signed_assembly_params(**@options)

      # Fixed vectors generated with Python's hmac over these exact UTF-8 bytes.
      params = '{"template_id":"template-id","notify_url":"https://example.test/notify",' \
        '"fields":{"upload_id":"upload-id"},"nonce":"upload-nonce",' \
        '"auth":{"key":"workspace-key","max_size":1024,"expires":"2030-01-02T03:04:05Z"}}'
      signature = "sha384:3e77609284ae0d26efa7846a9e0cfebef0222d33c4f91e6171915a307e9e6ad2e0d55e526c50fd2f80d2e05908e5abb8"
      _(signed).must_equal({params: params, signature: signature})
    end

    it "must preserve the signature through multipart encoding with pretty printing enabled" do
      original_dump_options = MultiJson.dump_options
      MultiJson.dump_options = {pretty: true}

      caption = "café\r\nline 2\nline 3"
      signed = @client.signed_assembly_params(**@options, fields: {caption: caption})
      params = signed.fetch(:params)
      # Browsers normalize line endings in multipart form values to CRLF.
      submitted_params = params.gsub(/\r\n|\r|\n/, "\r\n")
      digest = OpenSSL::HMAC.hexdigest("sha384", @client.secret, submitted_params)

      _(signed.fetch(:signature)).must_equal "sha384:#{digest}"
      _(params).must_equal JSON.generate(JSON.parse(params))
      _(JSON.parse(params).dig("fields", "caption")).must_equal caption
    ensure
      MultiJson.dump_options = original_dump_options
    end

    it "must support SHA-256 request signatures" do
      signed = @client.signed_assembly_params(**@options, algorithm: "sha256")

      _(signed[:signature]).must_equal "sha256:7025d44dfc54e25d26fea4f82f906fa21269561fd84230030af465bb44fd7ddf"
    end

    it "must accept SDK steps, default the expiry and generate a fresh nonce" do
      step = @client.step("resize", "/image/resize", width: 320)
      with_singleton_method(Time, :now, proc { Time.utc(2029, 1, 2, 3, 0, 0) }) do
        first = JSON.parse(@client.signed_assembly_params(steps: step).fetch(:params))
        second = JSON.parse(@client.signed_assembly_params(steps: step, nonce: nil).fetch(:params))

        _(first.fetch("steps")).must_equal({"resize" => {"robot" => "/image/resize", "width" => 320}})
        _(first.dig("auth", "expires")).must_equal "2029/01/02 03:05:00+00:00"
        _(first.fetch("nonce")).wont_be_empty
        _(first.fetch("nonce")).wont_equal second.fetch("nonce")
      end
    end

    it "must reject client options and unsupported algorithms" do
      assert_raises(ArgumentError) { @client.signed_assembly_params(**@options, tries: 3) }
      assert_raises(ArgumentError) { @client.signed_assembly_params(**@options, algorithm: "md5") }
    end

    it "must require an Auth Secret" do
      client = Transloadit.new(key: "workspace-key", secret: "")

      assert_raises(Transloadit::Exception::MissingSecret) { client.signed_assembly_params(**@options) }
    end

    it "must reject files supplied as signed metadata" do
      assert_raises ArgumentError do
        @client.signed_assembly_params(**@options, fields: {upload: StringIO.new("file bytes")})
      end
    end
  end

  describe "notification verification" do
    before do
      @client = Transloadit.new(key: "workspace-key", secret: "notification-secret")
      @payload = "{\n  \"ok\": \"ASSEMBLY_COMPLETED\", \"assembly_id\": \"assembly-id\", \"label\": \"café\"\n}"
      # Fixed vectors generated with Python's hmac using notification-secret.
      @signature = "f1e3e0d6c7eed5442a6cdf9355607a9e77875657"
      @sha256 = "sha256:9f42ea52cb4f0c0f331f847e1cea610adde296ae881f9079d80f63763810ba99"
      @sha384 = "sha384:2ae90786751b7a3c744632db20dd7b5d9ca663d98c79541bdd19e6bb3eabc64b52ec6bff171404ab0f8d33a30aaffccc"
    end

    it "must verify prefixed signatures over the exact received JSON" do
      status = @client.verify_notification!(
        "transloadit" => @payload, "signature" => "sha1:#{@signature}"
      )

      _(status).must_equal({"ok" => "ASSEMBLY_COMPLETED", "assembly_id" => "assembly-id", "label" => "café"})
    end

    it "must accept legacy signatures and symbol form-field keys" do
      status = @client.verify_notification!(transloadit: @payload, signature: @signature)

      _(status.fetch("assembly_id")).must_equal "assembly-id"
    end

    it "must read signed UTF-8 bytes even when the form declares another encoding" do
      payload = @payload.dup.force_encoding(Encoding::ISO_8859_1).freeze
      status = @client.verify_notification!(transloadit: payload, signature: @signature)

      _(status.fetch("label")).must_equal "café"
    end

    it "must respect symbolized keys when decoding verified notifications" do
      original_options = MultiJson.load_options
      MultiJson.load_options = {symbolize_keys: true}

      status = @client.verify_notification!(transloadit: @payload, signature: @signature)
      _(status.fetch(:assembly_id)).must_equal "assembly-id"
    ensure
      MultiJson.load_options = original_options
    end

    it "must reject a notification signed with a different secret" do
      signature = "e891145dcfd1be6ddb0e28056baf6b18aa3410ce"

      assert_raises Transloadit::Exception::InvalidSignature do
        @client.verify_notification!(transloadit: @payload, signature: signature)
      end
    end

    it "must reject changed payload bytes even when the parsed status is identical" do
      compact = MultiJson.dump(JSON.parse(@payload))

      assert_raises Transloadit::Exception::InvalidSignature do
        @client.verify_notification!(transloadit: compact, signature: @signature)
      end
    end

    it "must reject malformed signatures before comparing or parsing" do
      assert_raises Transloadit::Exception::InvalidSignature do
        @client.verify_notification!(transloadit: "invalid JSON", signature: "sha1:short")
      end
      assert_raises Transloadit::Exception::InvalidSignature do
        @client.verify_notification!(transloadit: @payload, signature: "sha256:#{@signature}")
      end
      assert_raises Transloadit::Exception::InvalidSignature do
        @client.verify_notification!(transloadit: @payload, signature: "g" * 40)
      end
    end

    it "must reject missing or incorrectly typed fields" do
      assert_raises(Transloadit::Exception::InvalidSignature) { @client.verify_notification!({}) }
      assert_raises(Transloadit::Exception::InvalidSignature) { @client.verify_notification!(nil) }
      assert_raises Transloadit::Exception::InvalidSignature do
        @client.verify_notification!(transloadit: {}, signature: @signature)
      end
      assert_raises Transloadit::Exception::InvalidSignature do
        @client.verify_notification!(transloadit: @payload, signature: nil)
      end
    end

    it "must fail as a configuration error without an Auth Secret" do
      client = Transloadit.new(key: "workspace-key")
      error = assert_raises Transloadit::Exception::MissingSecret do
        client.verify_notification!(transloadit: @payload, signature: @signature)
      end

      _(error.message).must_equal "An Auth Secret is required to verify notifications"
    end

    it "must report authentication failures without exposing notification contents" do
      error = assert_raises Transloadit::Exception::InvalidSignature do
        @client.verify_notification!(transloadit: @payload, signature: "0" * 40)
      end

      _(error.message).must_equal "Invalid notification signature"
    end

    it "must only parse malformed JSON after successfully verifying its signature" do
      payload = "invalid JSON"
      signature = "5de1a9b9343dcebc9aff1398ffa935f9641d3899"

      assert_raises MultiJson::ParseError do
        @client.verify_notification!(transloadit: payload, signature: signature)
      end
    end

    it "must verify both documented header algorithms over the exact received JSON" do
      status = @client.verify_notification!({"transloadit" => @payload}, header_signature: @sha256)
      _(status.fetch("label")).must_equal "café"

      status = @client.verify_notification!({transloadit: @payload}, header_signature: @sha384, algorithm: "sha384")
      _(status.fetch("assembly_id")).must_equal "assembly-id"
    end

    it "must reject missing, mismatched and malformed headers when the algorithm is pinned" do
      fields = {transloadit: @payload, signature: @signature}
      unsigned = @sha384.delete_prefix("sha384:")
      [nil, @sha256, unsigned, "sha1:#{@signature}", "sha384:short", "sha384:\xff"].each do |header|
        assert_raises Transloadit::Exception::InvalidSignature do
          @client.verify_notification!(fields, header_signature: header, algorithm: "sha384")
        end
      end
    end

    it "must reject an invalid supplied header even with a valid legacy signature" do
      fields = {transloadit: @payload, signature: @signature}
      wrong_secret = "sha384:9c781e2b2ea741e1ff120d474f0e9c6dd00e8156758c7b2f5ae14fed7d6e5ed30d8102c82b930c7e0344e825fda32ce5"

      assert_raises Transloadit::Exception::InvalidSignature do
        @client.verify_notification!(fields, header_signature: wrong_secret)
      end
      assert_raises Transloadit::Exception::InvalidSignature do
        @client.verify_notification!({transloadit: @payload + "\n"}, header_signature: @sha384)
      end
    end

    it "must report invalid verifier configuration separately from authentication failures" do
      fields = {transloadit: @payload, signature: @signature}

      assert_raises ArgumentError do
        @client.verify_notification!(fields, notification_signature_algo: "sha384")
      end
      assert_raises ArgumentError do
        @client.verify_notification!(**fields, notification_signature_algo: "sha384")
      end
      assert_raises ArgumentError do
        @client.verify_notification!(fields, header_signature: @sha384, algorithm: "sha512")
      end
    end

    it "must reject authenticated JSON without an Assembly status code" do
      fields = {transloadit: '{"assembly_id":"assembly-id"}'}
      signature = "sha384:f9483bcb7296ab51964457e1ffbc4c57472b6e160faf9cb05cf134216d2360d27195467ddd5bffe9f5dc94b8f5f66cbb"

      assert_raises Transloadit::Exception::InvalidNotification do
        @client.verify_notification!(fields, header_signature: signature, algorithm: "sha384")
      end
    end

    it "must accept a signed Assembly error status with a null Assembly ID" do
      fields = {transloadit: '{"error":"ASSEMBLY_CRASHED","assembly_id":null}'}
      signature = "sha256:3d3aa418ea329744a88698b3dd2771eea19b0e6c18751e039533ee55a5442bfa"

      status = @client.verify_notification!(fields, header_signature: signature, algorithm: "sha256")

      _(status.fetch("error")).must_equal "ASSEMBLY_CRASHED"
      assert_nil status.fetch("assembly_id")
    end
  end

  it "must allow initialization" do
    t = Transloadit.new(key: @key, secret: @secret)
    _(t).must_be_kind_of Transloadit
  end

  it "must not be initialized with no arguments" do
    _(lambda { Transloadit.new }).must_raise ArgumentError
  end

  it "must require a key" do
    _(lambda { Transloadit.new(secret: @secret) }).must_raise ArgumentError
  end

  it "must not require a secret" do
    t = Transloadit.new(key: @key)
    _(t).must_be_kind_of Transloadit
  end

  it "must provide a default duration" do
    _(Transloadit.new(key: @key).duration).wont_be_nil
  end

  describe "when initialized" do
    before do
      @transloadit = Transloadit.new(
        key: @key,
        secret: @secret,
        duration: @duration,
        max_size: @max_size
      )
    end

    it "must allow access to the key" do
      _(@transloadit.key).must_equal @key
    end

    it "must allow access to the secret" do
      _(@transloadit.secret).must_equal @secret
    end

    it "must allow access to the duration" do
      _(@transloadit.duration).must_equal @duration
    end

    it "must allow access to the max_size" do
      _(@transloadit.max_size).must_equal @max_size
    end

    it "must create steps" do
      step = @transloadit.step("resize", "/image/resize", width: 320)

      _(step).must_be_kind_of Transloadit::Step
      _(step.name).must_equal "resize"
      _(step.robot).must_equal "/image/resize"
      _(step.options).must_equal({width: 320})
    end

    it "must create assembly api instances" do
      step = @transloadit.step(nil, nil)
      assembly = @transloadit.assembly steps: step

      _(assembly).must_be_kind_of Transloadit::Assembly
      _(assembly.steps).must_equal step.to_hash
    end

    it "must create assemblies with multiple steps" do
      steps = [
        @transloadit.step("step1", nil),
        @transloadit.step("step2", nil)
      ]

      assembly = @transloadit.assembly steps: steps
      _(assembly.steps).must_equal steps.inject({}) { |h, s| h.merge s }
    end

    it "must get user billing report" do
      VCR.use_cassette "fetch_billing" do
        bill = Transloadit.new(key: "").bill(9, 2016)
        _(bill["ok"]).must_equal "BILL_FOUND"
        _(bill["invoice_id"]).must_equal "76fe5df1c93a0a530f3e583805cf98b4"
      end
    end

    it "must create template api instances" do
      template = @transloadit.template
      _(template).must_be_kind_of Transloadit::Template
    end

    it "must inspect like a hash" do
      _(@transloadit.inspect).must_equal @transloadit.to_hash.inspect
    end

    it "must produce Transloadit-compatible hash output" do
      _(@transloadit.to_hash[:key]).must_equal @key
      _(@transloadit.to_hash[:max_size]).must_equal @max_size
      _(@transloadit.to_hash[:expires])
        .must_match %r{\d{4}/\d{2}/\d{2} \d{2}:\d{2}:\d{2}\+00:00}
    end

    it "must produce Transloadit-compatible JSON output" do
      fixed_time = Time.utc(2025, 10, 28, 0, 0, 0)
      with_singleton_method(Time, :now, proc { fixed_time }) do
        _(@transloadit.to_json).must_equal MultiJson.dump(@transloadit.to_hash)
      end
    end
  end

  describe "with no secret" do
    before do
      @transloadit = Transloadit.new(key: @key)
    end

    it "must not include a secret in its hash output" do
      _(@transloadit.to_hash.keys).wont_include :secret
    end

    it "must not include a secret in its JSON output" do
      _(@transloadit.to_json).must_equal MultiJson.dump(@transloadit.to_hash)
    end
  end
end
