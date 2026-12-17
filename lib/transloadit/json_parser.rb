require "transloadit"

# @api private
module Transloadit::JsonParser
  # Older MultiJson passes options positionally, but JSON 3 requires keywords.
  LEGACY_JSON_GEM = if JSON::VERSION.to_i >= 3 && Gem::Version.new(MultiJson::VERSION) < Gem::Version.new("1.21.2")
    MultiJson.current_adapter(adapter: :json_gem)
  end

  def self.load(payload)
    return MultiJson.load(payload) unless LEGACY_JSON_GEM && MultiJson.adapter == LEGACY_JSON_GEM
    return nil if payload.nil? || payload.b.match?(/\A\s*\z/)

    # Keep application settings without forwarding the adapter's obsolete defaults.
    options = LEGACY_JSON_GEM.load_options({}).merge(MultiJson.load_options({}))
    options[:symbolize_names] = true if options.delete(:symbolize_keys)
    JSON.parse(payload, **options.except(:create_additions, :quirks_mode))
  rescue JSON::ParserError => error
    raise MultiJson::ParseError.build(error, payload)
  end
end
