require "transloadit"

# @api private
module Transloadit::JsonParser
  # Older MultiJson passes options positionally, but JSON 3 requires keywords.
  version = MultiJson::VERSION.split(".").map(&:to_i)
  LEGACY_JSON_GEM = if JSON::VERSION.to_i >= 3 && (version <=> [1, 21, 2]).negative?
    MultiJson.current_adapter(adapter: :json_gem)
  end

  def self.load(payload)
    return MultiJson.load(payload) unless LEGACY_JSON_GEM && MultiJson.adapter == LEGACY_JSON_GEM

    source = payload.respond_to?(:read) ? payload.read : payload
    bytes = source&.b
    # MultiJson versions differ on whether a blank body is nil or a parse error.
    return MultiJson.load(source) if bytes.nil? || bytes.match?(/\A\s*\z/)

    bytes.force_encoding(Encoding::UTF_8)
    raise JSON::ParserError, "Invalid UTF-8 byte sequence in JSON input" unless bytes.valid_encoding?

    options = load_options(LEGACY_JSON_GEM).merge(load_options(MultiJson))
    JSON.parse(bytes, **options)
  rescue JSON::ParserError => error
    raise MultiJson::ParseError.build(error, payload)
  end

  # Normalize the old spelling before merging so global options win over adapter defaults.
  def self.load_options(config)
    options = config.load_options({})
    # MultiJson returns its shared defaults when no options were set. Let JSON 3
    # reject obsolete options if the application explicitly supplied them.
    if config == LEGACY_JSON_GEM && options.equal?(config.default_load_options)
      options = options.except(:create_additions, :quirks_mode)
    end
    return options unless options.key?(:symbolize_keys)

    {symbolize_names: options[:symbolize_keys]}.merge(options.except(:symbolize_keys))
  end
  private_class_method :load_options
end
