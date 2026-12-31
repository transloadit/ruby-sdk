require "test_helper"

describe Transloadit do
  before do
    @auth_key = "my-key"
    @auth_secret = "my-secret"
    @transloadit = Transloadit.new(key: @auth_key, secret: @auth_secret)
    @workspace = "my-app"
    @template = "test-smart-cdn"
    @input = "inputs/prinsengracht.jpg"
    @expire_at = 1732550672867
  end

  describe "#signed_smart_cdn_url" do
    it "requires workspace" do
      assert_raises ArgumentError, "workspace is required" do
        @transloadit.signed_smart_cdn_url(
          workspace: nil,
          template: @template,
          input: @input
        )
      end

      assert_raises ArgumentError, "workspace is required" do
        @transloadit.signed_smart_cdn_url(
          workspace: "",
          template: @template,
          input: @input
        )
      end
    end

    it "requires template" do
      assert_raises ArgumentError, "template is required" do
        @transloadit.signed_smart_cdn_url(
          workspace: @workspace,
          template: nil,
          input: @input
        )
      end

      assert_raises ArgumentError, "template is required" do
        @transloadit.signed_smart_cdn_url(
          workspace: @workspace,
          template: "",
          input: @input
        )
      end
    end

    it "requires input" do
      assert_raises ArgumentError, "input is required" do
        @transloadit.signed_smart_cdn_url(
          workspace: @workspace,
          template: @template,
          input: nil
        )
      end
    end

    it "allows empty input string" do
      params = {
        workspace: @workspace,
        template: @template,
        input: "",
        expire_at_ms: @expire_at
      }
      expected_url = "https://my-app.tlcdn.com/test-smart-cdn/?auth_key=my-key&exp=1732550672867&sig=sha256%3Ad5e13df4acde8d4aaa0f34534489e54098b5128c54392600ed96dd77669a533e"

      url = @transloadit.signed_smart_cdn_url(**params)
      assert_equal expected_url, url

      if (cli_url = run_transloadit_smart_sig(params, key: @auth_key, secret: @auth_secret))
        assert_equal expected_url, cli_url
      end
    end

    it "uses instance credentials" do
      params = {
        workspace: @workspace,
        template: @template,
        input: @input,
        expire_at_ms: @expire_at
      }
      expected_url = "https://my-app.tlcdn.com/test-smart-cdn/inputs%2Fprinsengracht.jpg?auth_key=my-key&exp=1732550672867&sig=sha256%3A8620fc2a22aec6081cde730b7f3f29c0d8083f58a68f62739e642b3c03709139"

      url = @transloadit.signed_smart_cdn_url(**params)
      assert_equal expected_url, url

      if (cli_url = run_transloadit_smart_sig(params, key: @auth_key, secret: @auth_secret))
        assert_equal expected_url, cli_url
      end
    end

    it "includes empty width parameter" do
      params = {
        workspace: @workspace,
        template: @template,
        input: @input,
        expire_at_ms: @expire_at,
        url_params: {
          width: "",
          height: 200
        }
      }
      expected_url = "https://my-app.tlcdn.com/test-smart-cdn/inputs%2Fprinsengracht.jpg?auth_key=my-key&exp=1732550672867&height=200&width=&sig=sha256%3Aebf562722c504839db97165e657583f74192ac4ab580f1a0dd67d3d868b4ced3"

      url = @transloadit.signed_smart_cdn_url(**params)
      assert_equal expected_url, url

      if (cli_url = run_transloadit_smart_sig(params, key: @auth_key, secret: @auth_secret))
        assert_equal expected_url, cli_url
      end
    end

    it "handles nil values in parameters" do
      params = {
        workspace: @workspace,
        template: @template,
        input: @input,
        expire_at_ms: @expire_at,
        url_params: {
          width: nil,
          height: 200
        }
      }
      expected_url = "https://my-app.tlcdn.com/test-smart-cdn/inputs%2Fprinsengracht.jpg?auth_key=my-key&exp=1732550672867&height=200&sig=sha256%3Ad6897a0cb527a14eaab13c54b06f53527797c553d8b7e5d0b1a5df237212f083"

      url = @transloadit.signed_smart_cdn_url(**params)
      assert_equal expected_url, url

      if (cli_url = run_transloadit_smart_sig(params, key: @auth_key, secret: @auth_secret))
        assert_equal expected_url, cli_url
      end
    end

    it "handles array values in parameters" do
      params = {
        workspace: @workspace,
        template: @template,
        input: @input,
        expire_at_ms: @expire_at,
        url_params: {
          tags: ["landscape", "amsterdam", nil, ""],
          height: 200
        }
      }
      expected_url = "https://my-app.tlcdn.com/test-smart-cdn/inputs%2Fprinsengracht.jpg?auth_key=my-key&exp=1732550672867&height=200&tags=landscape&tags=amsterdam&tags=&sig=sha256%3Aff46eb0083d64b250b2e4510380e333f67da855b2401493dee7a706a47957d3f"

      url = @transloadit.signed_smart_cdn_url(**params)
      assert_equal expected_url, url

      if (cli_url = run_transloadit_smart_sig(params, key: @auth_key, secret: @auth_secret))
        assert_equal expected_url, cli_url
      end
    end

    # The expected URLs were created with getSignedSmartCdnUrl from @transloadit/utils.
    {
      "spaces" => [
        "my file.jpg", {"my key" => "a b"},
        "my%20file.jpg?auth_key=my-key&exp=1732550672867&my+key=a+b&sig=sha256%3A813623b9d01e4f2a1fa6cf533b28fde1b966d6f654f446179fe0e32558fcfffc"
      ],
      "parentheses" => [
        "photo (1).jpg", {"size(px)" => "(1)"},
        "photo%20(1).jpg?auth_key=my-key&exp=1732550672867&size%28px%29=%281%29&sig=sha256%3Abdee8504a194ca9404cc6107ca161abc85f975693b392cee00445644a3c52771"
      ],
      "exclamation marks, quotes and asterisks" => [
        "it's*new!.jpg", {"k!'*" => "it's*new!"},
        "it's*new!.jpg?auth_key=my-key&exp=1732550672867&k%21%27*=it%27s*new%21&sig=sha256%3A4457baaa6649df9b871e985d83913f9c4d76271f208505b7965101b42c4f24be"
      ],
      "plus signs and tildes" => [
        "a+b~c.jpg", {"k+~" => "a+b~c"},
        "a%2Bb~c.jpg?auth_key=my-key&exp=1732550672867&k%2B%7E=a%2Bb%7Ec&sig=sha256%3A38af19b15c07cac1c10b69e1ad7c6308f1917cb225ab5ed0e525af85a0403f3e"
      ],
      "ampersands, equals signs and percent signs" => [
        "a&b=c%20d.jpg", {"k&=%" => "a&b=c%20d"},
        "a%26b%3Dc%2520d.jpg?auth_key=my-key&exp=1732550672867&k%26%3D%25=a%26b%3Dc%2520d&sig=sha256%3A9b1dd70847b3745e9ff5f1566bd356de39bf2e500b31af132c87814d520e8cb2"
      ],
      "slashes" => [
        "/a//b/c.jpg", {"k/" => "a/b"},
        "%2Fa%2F%2Fb%2Fc.jpg?auth_key=my-key&exp=1732550672867&k%2F=a%2Fb&sig=sha256%3A2ce4e168254d93580b7689f15c62675c96d12adf108d98cadabea741758d07ba"
      ],
      "non-ASCII characters" => [
        "café 日本.jpg", {"ü" => "é日"},
        "caf%C3%A9%20%E6%97%A5%E6%9C%AC.jpg?auth_key=my-key&exp=1732550672867&%C3%BC=%C3%A9%E6%97%A5&sig=sha256%3A09da4c38489954c1b5082b0d1b8c21e804051ad5ab96ac298f2a90744d29ec2b"
      ],
      "emoji" => [
        "😀.jpg", {"😀" => "👍🏽"},
        "%F0%9F%98%80.jpg?auth_key=my-key&exp=1732550672867&%F0%9F%98%80=%F0%9F%91%8D%F0%9F%8F%BD&sig=sha256%3A1bebaa73ee0009d38dba717b60bfe199fc88202ae591c305aca84aeb7cd3f180"
      ],
      "other punctuation" => [
        "a\"\#$,:;<>?@[]\\^`{|}-_.\n.jpg", {"p" => "\"\#$,:;<>?@[]\\^`{|}-_.\n"},
        "a%22%23%24%2C%3A%3B%3C%3E%3F%40%5B%5D%5C%5E%60%7B%7C%7D-_.%0A.jpg?auth_key=my-key&exp=1732550672867&p=%22%23%24%2C%3A%3B%3C%3E%3F%40%5B%5D%5C%5E%60%7B%7C%7D-_.%0A&sig=sha256%3Aaa221a84da617ca9c1a65b204519851f703acd986a81d9667d4a0d70d56d64e0"
      ],
      "empty values" => [
        "", {"empty" => "", "list" => ["", ""]},
        "?auth_key=my-key&empty=&exp=1732550672867&list=&list=&sig=sha256%3A3d6534e63d39526a6587bcd5253c2d972d878c40de194c4a1b5c22d0402392d8"
      ],
      "repeated parameters" => [
        "a.jpg", {"tag" => ["b (2)", "a (1)", "b (2)"]},
        "a.jpg?auth_key=my-key&exp=1732550672867&tag=b+%282%29&tag=a+%281%29&tag=b+%282%29&sig=sha256%3Afb291f5a5eac61a987b568821c579793c7bebf7e7b98f2ba590f74eb33a29459"
      ],
      "the sort order" => [
        "a.jpg",
        {"z" => 1, "exq" => 2, "a b" => 3, "a" => 4, "a+" => 5, "B" => 6, "~" => 7, "😀" => 8, "～" => 9, "é" => 10},
        "a.jpg?B=6&a=4&a+b=3&a%2B=5&auth_key=my-key&exp=1732550672867&exq=2&z=1&%7E=7&%C3%A9=10&%F0%9F%98%80=8&%EF%BD%9E=9&sig=sha256%3A0f8edacdb07895b5d807367604d675e03501a739b40166361a4cab7817a31a5f"
      ]
    }.each do |name, (input, url_params, expected)|
      it "encodes #{name} like the JavaScript SDK" do
        url = @transloadit.signed_smart_cdn_url(
          workspace: @workspace, template: @template, input: input,
          url_params: url_params, expire_at_ms: @expire_at
        )
        assert_equal "https://my-app.tlcdn.com/test-smart-cdn/#{expected}", url
        assert_equal Encoding::UTF_8, url.encoding
      end
    end

    it "replaces reserved parameters" do
      urls = [{}, {sig: "x"}, {"sig" => ["x", "y"], :auth_key => "x", "exp" => 1}].map do |url_params|
        @transloadit.signed_smart_cdn_url(
          workspace: "workspace", template: "template", input: "input",
          url_params: url_params, expire_at_ms: 1732550672867
        )
      end

      assert_equal 1, urls.uniq.length
    end

    it "converts strings in other encodings to UTF-8" do
      urls = ["é", "é".encode("ISO-8859-1"), "é".b].map do |text|
        @transloadit.signed_smart_cdn_url(
          workspace: "workspace", template: "template", input: text,
          url_params: {text => text}, expire_at_ms: 1732550672867
        )
      end

      assert_includes urls.first, "/%C3%A9?"
      assert_includes urls.first, "%C3%A9=%C3%A9"
      assert_equal 1, urls.uniq.length
    end

    it "sorts binary names as UTF-8" do
      urls = [["é", "Ω"], ["é".b, "Ω"], ["é", "Ω".b]].map do |names|
        @transloadit.signed_smart_cdn_url(
          workspace: "workspace", template: "template", input: "input",
          url_params: names.to_h { |name| [name, 1] }, expire_at_ms: 1732550672867
        )
      end

      assert_match(/%C3%A9=1&%CE%A9=1/, urls.first)
      assert_equal 1, urls.uniq.length
    end

    it "encodes the workspace, template and auth key like the JavaScript SDK" do
      url = Transloadit.new(key: "my key~(1)*", secret: @auth_secret).signed_smart_cdn_url(
        workspace: "my (app)", template: "it's a+b~*!", input: "a.jpg", expire_at_ms: @expire_at
      )
      assert_equal "https://my%20(app).tlcdn.com/it's%20a%2Bb~*!/a.jpg?auth_key=my+key%7E%281%29*&exp=1732550672867&sig=sha256%3Aba38edcc1df0503a34440c46000fe9fb16d922f4f92ad0110cbfcc328443d74d", url
    end
  end
end
