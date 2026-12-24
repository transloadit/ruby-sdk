require "test_helper"

describe "Escape IDs in request paths" do
  escaped_values = {
    "a/../b?c=d#e%2f" => "a%2F..%2Fb%3Fc=d%23e%252f",
    "a b\\ü\n\u007F" => "a%20b%5C%C3%BC%0A%7F",
    "AZaz09-._~!$&'()*+,;=:@" => "AZaz09-._~!$&'()*+,;=:@",
    "name@latest" => "name@latest",
    "a/builtin/x" => "a%2Fbuiltin%2Fx"
  }
  # The part after "builtin/", which is a separate segment for Templates only.
  builtin_names = {
    "encode-hls-video@latest" => "encode-hls-video@latest",
    "encode-hls-video@0.0.1" => "encode-hls-video@0.0.1",
    "encode-hls-video" => "encode-hls-video",
    "../bill" => "..%2Fbill",
    "x/../../bill" => "x%2F..%2F..%2Fbill",
    "x@.." => "x@..",
    "x@1/../../bill" => "x@1%2F..%2F..%2Fbill",
    "x@1\n" => "x@1%0A",
    "/x" => "%2Fx"
  }
  api = "https://api2.transloadit.com"
  normal_id = "76fe5df1c93a0a530f3e583805cf98b4"

  client = Transloadit.new(key: "key", secret: "secret")

  {
    "Assembly#get" => [->(id) { client.assembly.get(id) }, "GET", "/assemblies/%s"],
    "Assembly#replay" => [->(id) { client.assembly.replay(id) }, "POST", "/assemblies/%s/replay"],
    "Assembly#replay_notification" => [
      ->(id) { client.assembly.replay_notification(id) }, "POST", "/assembly_notifications/%s/replay"
    ],
    "Template#get" => [->(id) { client.template.get(id) }, "GET", "/templates/%s"],
    "Template#update" => [->(id) { client.template.update(id) }, "PUT", "/templates/%s"],
    "Template#delete" => [->(id) { client.template.delete(id) }, "DELETE", "/templates/%s"],
    "Transloadit#bill" => [->(year) { client.bill(9, year) }, "GET", "/bill/%s-09"]
  }.each do |name, (call, verb, path)|
    describe name do
      it "sends the value as one escaped segment" do
        escaped_values.each do |value, escaped|
          _(request_targets { call.call(value) }).must_equal [[verb, path.sub("%s") { escaped }, api]]
        end
      end

      it "sends a normal value unchanged" do
        _(request_targets { call.call(normal_id) }).must_equal [[verb, path.sub("%s", normal_id), api]]
      end

      it "keeps the slash of a Builtin Template only for Templates" do
        builtin_names.each do |builtin_name, escaped|
          sent = "builtin#{name.start_with?("Template#") ? "/" : "%2F"}#{escaped}"
          _(request_targets { call.call("builtin/#{builtin_name}") }).must_equal [[verb, path.sub("%s") { sent }, api]]
        end
      end

      it "rejects values that cannot be a segment before sending a request" do
        invalid_values = ["", nil, ".", "..", "%2e", "%2E", ".%2e", "%2E.", "%2e%2E"]
        invalid_values += invalid_values.map { |value| "builtin/#{value}" } if name.start_with?("Template#")
        invalid_values.each do |invalid|
          targets = request_targets do
            assert_raises(ArgumentError, invalid.inspect) { call.call(invalid) }
          end
          _(targets).must_be_empty
        end
      end
    end
  end

  it "sends the month of a bill as two digits" do
    _(request_targets { client.bill("9", 2026) }).must_equal [["GET", "/bill/2026-09", api]]
  end

  it "rejects a month that is not a number before sending a request" do
    ["", nil, ".", "..", "%2e", "%2E%2e", "9/../10", "9?a=b#c"].each do |month|
      targets = request_targets do
        assert_raises(ArgumentError, month.inspect) { client.bill(month, 2026) }
      end
      _(targets).must_be_empty
    end
  end
end
