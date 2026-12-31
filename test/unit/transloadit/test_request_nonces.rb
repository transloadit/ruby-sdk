require "test_helper"

describe "Request nonces" do
  include WebMock::API

  before do
    WebMock.reset!
    @client = Transloadit.new(key: "key", secret: "secret")
    @sent = []
    @bodies = []
    stub_request(:any, /\Ahttps:\/\/api2\.transloadit\.com\//).to_return do |request|
      fields = URI.decode_www_form(request.body.to_s.empty? ? request.uri.query.to_s : request.body).to_h
      @sent << fields
      {body: @bodies.shift || '{"ok":"OK"}'}
    end
  end

  after do
    WebMock.reset!
  end

  def sent_params
    @sent.map { |fields| JSON.parse(fields.fetch("params")) }
  end

  it "differ between signed requests with the same parameters" do
    fixed_time = Time.utc(2025, 10, 28)
    requests = {
      create: -> { @client.assembly.create! },
      list: -> { @client.assembly.list },
      replay: -> { @client.assembly.replay("id") },
      update: -> { @client.template.update("id", name: "name") },
      delete: -> { @client.template.delete("id") },
      bill: -> { @client.bill(9, 2016) }
    }

    requests.each do |name, request|
      @sent.clear
      with_singleton_method(Time, :now, proc { fixed_time }) { 2.times { request.call } }

      nonces = sent_params.map { |params| params["nonce"] }
      nonces.each { |nonce| assert_match(/\A[0-9a-f-]{36}\z/, nonce, name) }
      assert_equal 2, nonces.uniq.length, name
      @sent.each do |fields|
        digest = OpenSSL::HMAC.hexdigest("sha384", "secret", fields.fetch("params"))
        assert_equal "sha384:#{digest}", fields.fetch("signature"), name
      end
    end
  end

  it "differ between the attempts of a rate-limited request" do
    @bodies << '{"error":"RATE_LIMIT_REACHED","info":{"retryIn":0}}'
    assembly = @client.assembly
    assembly.define_singleton_method(:warn) { |_| }

    assembly.create!

    _(sent_params.map { |params| params["nonce"] }.compact.uniq.length).must_equal 2
  end

  it "keep the value set by the caller" do
    auth = {key: "key", nonce: "mine"}.freeze
    @client.assembly.list(auth: auth)
    @client.assembly.create!(auth: auth)
    Transloadit::Request.new("/assemblies", "secret").get("auth" => {"key" => "key", "nonce" => "mine"})
    _(sent_params.map { |params| params.dig("auth", "nonce") }).must_equal %w[mine mine mine]
    sent_params.each { |params| _(params.keys).wont_include "nonce" }

    @sent.clear
    @client.assembly(nonce: "mine").create!
    _(sent_params.first["nonce"]).must_equal "mine"
    _(sent_params.first["auth"].keys).wont_include "nonce"
  end

  it "replace blank values set by the caller" do
    [nil, ""].each do |blank|
      @client.assembly.list(nonce: blank)
      @client.assembly.list("nonce" => blank)
      @client.assembly.list(auth: {key: "key", nonce: blank})
    end

    _(sent_params.map { |params| params["nonce"].to_s }.uniq.length).must_equal 6
    sent_params.each { |params| _(params["nonce"].to_s).wont_be_empty }
  end

  it "are added to auth values set by the caller" do
    auth = {"key" => "other-key"}.freeze
    2.times { Transloadit::Request.new("/assemblies", "secret").post(params: {"auth" => auth}) }

    _(sent_params.map { |params| params.dig("auth", "key") }).must_equal %w[other-key other-key]
    _(sent_params.map { |params| params["nonce"] }.compact.uniq.length).must_equal 2
  end

  it "are left out of unsigned requests and to_hash" do
    [nil, ""].each do |secret|
      client = Transloadit.new(key: "key", secret: secret)
      client.assembly.create!
      client.assembly.list
      client.bill
    end

    sent_params.each do |params|
      _(params.keys).wont_include "nonce"
      _(params["auth"].keys).wont_include "nonce"
    end
    _(@client.to_hash.keys).must_equal %i[key expires]
    _(@client.assembly.to_hash[:auth].keys).must_equal %i[key expires]
  end
end
