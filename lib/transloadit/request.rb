require "transloadit"

require "faraday"
require "faraday/multipart"
require "mime/types"
require "openssl"
require "securerandom"

#
# Wraps requests to the Transloadit API. Ensures all API requests return a
# parsed Transloadit::Response, and abstracts away finding a lightly-used
# instance on startup.
#
class Transloadit::Request
  # The default Transloadit API endpoint.
  API_ENDPOINT = URI.parse("https://api2.transloadit.com/")

  # Default trusted host patterns for absolute Transloadit API URLs.
  # Development domains such as "*.transloadit.dev" and "*.transloadit.work"
  # are opt-in and must be added explicitly to {.trusted_hosts=}.
  DEFAULT_TRUSTED_HOSTS = ["*.transloadit.com".freeze].freeze

  # Valid DNS hostname label (RFC 1123, ASCII).
  HOSTNAME_LABEL_PATTERN = /\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z/
  private_constant :HOSTNAME_LABEL_PATTERN

  # Valid TCP port string without leading zeroes.
  PORT_PATTERN = /\A[1-9]\d{0,4}\z/
  private_constant :PORT_PATTERN

  # The default headers to send to the API.
  API_HEADERS = {"Transloadit-Client" => "ruby-sdk:#{Transloadit::VERSION}"}

  # The timeouts, in seconds, accepted as +request_options+.
  REQUEST_OPTIONS = %i[timeout open_timeout read_timeout write_timeout].freeze

  # The HMAC algorithm used for calculation request signatures.
  HMAC_ALGORITHM = OpenSSL::Digest.new("sha384")

  class << self
    # @return [Array<String>] frozen list of trusted host patterns for absolute API URLs
    def trusted_hosts
      return @trusted_hosts if defined?(@trusted_hosts) && !@trusted_hosts.nil?
      return superclass.trusted_hosts if superclass.respond_to?(:trusted_hosts)

      DEFAULT_TRUSTED_HOSTS
    end

    # Sets the trusted host patterns allowed for absolute HTTPS API URLs.
    # Accepts exact hosts (e.g. "api2.example.test", "api2.example.test:8443")
    # and wildcard subdomain patterns (e.g. "*.transloadit.com", "*.transloadit.dev").
    #
    # @param [Enumerable<String>] hosts trusted host patterns
    # @return [Array<String>] the normalized, frozen trusted host list
    def trusted_hosts=(hosts)
      @trusted_hosts = _normalize_trusted_hosts(hosts)
    end

    # Restores {.trusted_hosts} to {DEFAULT_TRUSTED_HOSTS} (or clears a subclass override).
    #
    # @return [Array<String>] the effective trusted host list
    def reset_trusted_hosts!
      @trusted_hosts = equal?(Transloadit::Request) ? DEFAULT_TRUSTED_HOSTS : nil
      trusted_hosts
    end

    # Checks whether a hostname and port match the configured (or supplied) trusted hosts.
    #
    # @param [String] host hostname to check
    # @param [Integer] port TCP port (defaults to 443)
    # @param [Enumerable<String>, nil] trusted_hosts optional override list
    # @return [Boolean]
    def trusted_host?(host, port: URI::HTTPS::DEFAULT_PORT, trusted_hosts: nil)
      return false unless _valid_hostname?(host)
      return false unless port.is_a?(Integer) && (1..65535).cover?(port)

      normalized_host = host.downcase
      patterns = trusted_hosts.nil? ? self.trusted_hosts : _normalize_trusted_hosts(trusted_hosts)
      patterns.any? { |pattern| _host_matches_pattern?(normalized_host, port, pattern) }
    end

    # Parses and validates an API URL. Relative paths resolve against {API_ENDPOINT};
    # absolute URLs must use HTTPS and a configured trusted host.
    #
    # @param [String, URI] url relative API path or absolute HTTPS URL
    # @param [Enumerable<String>, nil] trusted_hosts optional override list
    # @param [Boolean] require_absolute when true, reject relative paths
    # @return [URI] the validated URI
    # @raise [ArgumentError] if the URL is blank, malformed, non-HTTPS, or untrusted
    def validate_url(url, trusted_hosts: nil, require_absolute: false)
      patterns = trusted_hosts.nil? ? nil : _normalize_trusted_hosts(trusted_hosts)
      parsed = _parse_url(url)
      raise ArgumentError, "Invalid API URL path" if parsed.path.is_a?(String) && parsed.path.start_with?("//")

      if require_absolute || parsed.scheme || parsed.host || parsed.port || parsed.userinfo || parsed.opaque
        _validate_absolute_uri!(parsed, trusted_hosts: patterns)
      else
        parsed
      end
    end

    # Parses and validates an absolute HTTPS API URL against trusted hosts.
    #
    # @param [String, URI] url absolute HTTPS URL
    # @param [Enumerable<String>, nil] trusted_hosts optional override list
    # @return [URI::HTTPS] the validated URI
    # @raise [ArgumentError] if the URL is blank, malformed, relative, non-HTTPS, or untrusted
    def validate_absolute_url(url, trusted_hosts: nil)
      validate_url(url, trusted_hosts: trusted_hosts, require_absolute: true)
    end

    private

    def _parse_url(url)
      raise ArgumentError, "API URL must not be blank" if url.nil?

      raw = if url.is_a?(String)
        url
      elsif url.is_a?(URI)
        url.to_s
      elsif url.respond_to?(:to_str)
        url.to_str
      elsif url.respond_to?(:to_path)
        url.to_path
      else
        raise ArgumentError, "API URL must be a String or URI"
      end
      raise ArgumentError, "API URL must be a String or URI" unless raw.is_a?(String)
      raise ArgumentError, "API URL must not be blank" if raw.empty?
      raise ArgumentError, "Invalid API URL" unless raw.ascii_only?
      raise ArgumentError, "Absolute API URLs must use HTTPS" if raw.start_with?("//")

      # URI.parse discards empty userinfo (e.g. "https://@host/path"), so check URI.split first.
      userinfo = URI.split(raw)[1]
      raise ArgumentError, "Absolute API URLs must not include userinfo" unless userinfo.nil?

      URI.parse(raw)
    rescue URI::Error
      raise ArgumentError, "Invalid API URL"
    end

    def _validate_absolute_uri!(parsed, trusted_hosts: nil)
      unless parsed.is_a?(URI::HTTPS) && parsed.scheme == "https"
        raise ArgumentError, "Absolute API URLs must use HTTPS"
      end
      raise ArgumentError, "Invalid API URL" unless parsed.opaque.nil?
      raise ArgumentError, "Absolute API URLs must not include userinfo" unless parsed.userinfo.nil?
      raise ArgumentError, "Invalid API host" unless _valid_hostname?(parsed.host)
      unless parsed.port.is_a?(Integer) && (1..65535).cover?(parsed.port)
        raise ArgumentError, "Invalid API port"
      end

      unless trusted_host?(parsed.host, port: parsed.port, trusted_hosts: trusted_hosts)
        host_label = parsed.host.downcase
        host_label = "#{host_label}:#{parsed.port}" if parsed.port != parsed.default_port
        raise ArgumentError, "Untrusted API host: #{host_label}"
      end

      parsed
    end

    def _normalize_trusted_hosts(hosts)
      if !hosts.is_a?(Enumerable) || hosts.is_a?(String) || hosts.is_a?(Hash)
        raise ArgumentError, "trusted_hosts must be an Enumerable of host patterns"
      end

      hosts.to_a.map { |entry| _normalize_trusted_host(entry) }.uniq.freeze
    end

    def _normalize_trusted_host(entry)
      raise ArgumentError, "Trusted host pattern must be a String" unless entry.is_a?(String)
      raise ArgumentError, "Invalid trusted host pattern" if entry.empty? || !entry.ascii_only?

      host_part, port_part, extra = entry.split(":", -1)
      raise ArgumentError, "Invalid trusted host pattern: #{entry.inspect}" unless extra.nil?

      port = nil
      unless port_part.nil?
        unless PORT_PATTERN.match?(port_part) && (1..65535).cover?(port_part.to_i)
          raise ArgumentError, "Invalid trusted host port: #{entry.inspect}"
        end
        port = port_part.to_i
      end

      normalized_host = host_part.downcase
      if normalized_host.start_with?("*.")
        base_domain = normalized_host.delete_prefix("*.")
        labels = base_domain.split(".", -1)
        unless _valid_hostname?(base_domain) && labels.length >= 2 && labels.last.match?(/[a-z]/)
          raise ArgumentError, "Invalid trusted host pattern: #{entry.inspect}"
        end
        normalized_host = "*.#{base_domain}"
      elsif !_valid_hostname?(normalized_host)
        raise ArgumentError, "Invalid trusted host pattern: #{entry.inspect}"
      end

      (port ? "#{normalized_host}:#{port}" : normalized_host).freeze
    end

    def _valid_hostname?(host)
      return false unless host.is_a?(String) && !host.empty? && host.ascii_only?
      return false if host.length > 253

      host.downcase.split(".", -1).all? { |label| HOSTNAME_LABEL_PATTERN.match?(label) }
    end

    def _host_matches_pattern?(normalized_host, port, pattern)
      pattern_host, pattern_port_str = pattern.split(":", 2)
      pattern_port = pattern_port_str ? pattern_port_str.to_i : URI::HTTPS::DEFAULT_PORT
      return false unless port == pattern_port

      if pattern_host.start_with?("*.")
        suffix = pattern_host[1..]
        normalized_host.end_with?(suffix) && normalized_host.length > suffix.length
      else
        normalized_host == pattern_host
      end
    end

    def _freeze_uri(uri)
      [uri.scheme, uri.user, uri.password, uri.host, uri.path, uri.query, uri.opaque, uri.fragment].each(&:freeze)
      uri.freeze
    end
  end

  # @return [URI] the deep-frozen API endpoint URI for the request
  attr_reader :url

  # @return [String] the authentication secret to sign the request with
  attr_accessor :secret

  #
  # Prepares a request against an endpoint URL, optionally with an encryption
  # secret. Relative paths resolve against {API_ENDPOINT}. Absolute URLs must
  # use HTTPS and match {.trusted_hosts} (or the optional +trusted_hosts:+ list).
  #
  # @param [String, URI] url the API path or absolute HTTPS endpoint
  # @param [String, nil] secret an optional secret with which to sign the request
  # @param [Enumerable<String>, nil] trusted_hosts optional per-request trusted host list
  # @param [Hash, nil] request_options optional timeouts in seconds; see {REQUEST_OPTIONS}
  #
  def initialize(url, secret = nil, trusted_hosts: nil, request_options: nil)
    @trusted_hosts = trusted_hosts.nil? ? nil : self.class.send(:_normalize_trusted_hosts, trusted_hosts)
    @request_options = self.class._normalize_request_options(request_options)
    self.url = url
    self.secret = secret
  end

  #
  # Performs an HTTP GET to the request's URL. Takes an optional hash of
  # query params.
  #
  # @param  [Hash] params additional query parameters
  # @return [Transloadit::Response] the response
  #
  def get(params = {})
    request! do
      api.get(@url.path + to_query(params), nil, API_HEADERS)
    end
  end

  #
  # Performs an HTTP DELETE to the request's URL. Takes an optional hash
  # containing the form-encoded payload.
  #
  # @param  [Hash] payload the payload to form-encode along with the POST
  # @return [Transloadit::Response] the response
  #
  def delete(payload = {})
    request! do
      api.delete(@url.path) do |request|
        request.headers.update(API_HEADERS)
        request.body = to_payload(payload)
      end
    end
  end

  #
  # Performs an HTTP POST to the request's URL. Takes an optional hash
  # containing the form-encoded payload.
  #
  # @param  [Hash] payload the payload to form-encode along with the POST
  # @return [Transloadit::Response] the response
  #
  def post(payload = {})
    request! do
      api.post(@url.path, to_payload(payload), API_HEADERS)
    end
  end

  #
  # Performs an HTTP PUT to the request's URL. Takes an optional hash
  # containing the form-encoded payload.
  #
  # @param  [Hash] payload the payload to form-encode along with the POST
  # @return [Transloadit::Response] the response
  #
  def put(payload = {})
    request! do
      api.put(@url.path, to_payload(payload), API_HEADERS)
    end
  end

  #
  # @return [String] a human-readable version of the prepared Request
  #
  def inspect
    @url.to_s.inspect
  end

  #
  # Computes an HMAC digest from the key and message.
  #
  # @param  [String] key     the secret key to sign with
  # @param  [String] message the message to sign
  # @return [String]         the signature of the message
  #
  def self._hmac(key, message)
    OpenSSL::HMAC.hexdigest HMAC_ALGORITHM, key, message
  end

  #
  # Validates timeouts and copies them, leaving out +nil+ values.
  #
  # @param  [Hash, nil] options the timeouts in seconds; see {REQUEST_OPTIONS}
  # @return [Hash]      a frozen copy
  #
  def self._normalize_request_options(options)
    return {}.freeze if options.nil?
    raise ArgumentError, "request_options must be a Hash" unless options.is_a?(Hash)

    unknown = options.keys - REQUEST_OPTIONS
    raise ArgumentError, "Unknown request_options: #{unknown.map(&:inspect).join(", ")}" unless unknown.empty?

    options.compact.each do |name, seconds|
      unless seconds.is_a?(Numeric) && seconds.real? && seconds.finite? && seconds.positive?
        raise ArgumentError, "#{name} must be a positive number of seconds"
      end
    end.freeze
  end

  #
  # Escapes a caller-supplied value as exactly one segment of a request path.
  # Keeps every character that RFC 3986 allows in a segment, because the API
  # matches Template names on the raw path.
  #
  # @param  [#to_s] value   the ID or other value to put in the path
  # @return [String]        the escaped segment
  # @raise  [ArgumentError] if the value is empty, "." or "..", also when percent-encoded,
  #   because HTTP clients normalize these
  #
  def self._escape_path_segment(value)
    segment = value.to_s.b
    raise ArgumentError, "Invalid ID in request path: #{value.inspect}" if segment.match?(/\A(?:\.|%2e){0,2}\z/i)

    segment.gsub(/[^A-Za-z0-9\-._~!$&'()*+,;=:@]/n) { |byte| format("%%%02X", byte.ord) }
  end

  protected

  def url=(value)
    @url = self.class.send(:_freeze_uri, self.class.validate_url(value, trusted_hosts: @trusted_hosts))
    @api = nil
  end

  #
  # Retrieves the current API endpoint. If the URL of the request contains a
  # hostname, then the validated HTTPS origin is used as the base endpoint.
  # Otherwise uses the class-level API base.
  #
  # @return [Faraday::Connection] the API endpoint for this instance
  #
  def api
    @api ||= if @url.host
      base = "#{@url.scheme}://#{@url.host.downcase}"
      base = "#{base}:#{@url.port}" if @url.port && @url.port != @url.default_port
      connection_for(base)
    else
      connection_for("#{API_ENDPOINT.scheme}://#{API_ENDPOINT.host}")
    end
  end

  def connection_for(base_url)
    Faraday.new(url: base_url, request: @request_options) do |connection|
      connection.request :multipart
      connection.request :url_encoded
      connection.adapter Faraday.default_adapter
    end
  end

  #
  # Updates the POST payload passed to be compliant with the Transloadit API
  # spec. JSONifies the value for the +params+ key and signs the request with
  # the instance's +secret+ if it exists.
  #
  # @param  [Hash] the payload to update
  # @return [Hash] the Transloadit-compliant POST payload
  #
  def to_payload(payload = nil)
    return {} if payload.nil?
    return {} if payload.respond_to?(:empty?) && payload.empty?

    # Create a new hash with JSONified params and a signature if a secret was provided.
    # Note: We first set :params and :signature to ensure that these are the first fields
    # in the multipart requests, before any file. Otherwise, a signature will only be transmitted
    # after all files have been uploaded. The order of the fields in a multipart request
    # follows the order of the entries in the returned hash here.
    # See https://github.com/transloadit/ruby-sdk/issues/51
    new_payload = {
      params: MultiJson.dump(with_nonce(payload[:params]))
    }
    sig = signature(new_payload[:params])
    new_payload[:signature] = sig unless sig.nil?

    payload.each do |key, value|
      next if key == :params || key == :signature

      new_payload[key] = upload?(value) ? multipart_file(value) : value
    end

    new_payload
  end

  def upload?(value)
    value.respond_to?(:read)
  end

  def multipart_file(file)
    path = file.path if file.respond_to?(:path)
    filename = file.original_filename if file.respond_to?(:original_filename)
    filename = File.basename(path) if filename.to_s.empty? && path
    filename = "upload" if filename.to_s.empty?

    content_type = file.content_type if file.respond_to?(:content_type)
    content_type = MIME::Types.type_for(path).first&.content_type if content_type.to_s.empty? && path
    content_type = "application/octet-stream" if content_type.to_s.empty?

    source = path || file
    Faraday::Multipart::FilePart.new(source, content_type, filename)
  end

  #
  # Updates the GET/DELETE params hash to be compliant with the Transloadit
  # API by URI escaping and encoding the params hash, and attaching a
  # signature.
  #
  # @param  [Hash] params the params to encode
  # @return [String] the URI-encoded and escaped query parameters
  #
  def to_query(params = nil)
    return "" if params.nil?
    return "" if params.respond_to?(:empty?) && params.empty?

    params_in_json = MultiJson.dump(with_nonce(params))
    uri_params = URI.encode_www_form_component(params_in_json)

    params = {
      params: uri_params,
      signature: signature(params_in_json)
    }

    "?" + params.map { |k, v| "#{k}=#{v}" if v }.compact.join("&")
  end

  #
  # Adds a fresh nonce to the params of a signed request, so that requests with
  # the same parameters differ. Keeps a nonce (not a blank one) set by the caller, at the top level
  # or in the older place inside +auth+.
  #
  # @param  [Hash] params the params to send
  # @return [Hash] the params, or a copy with a nonce
  #
  def with_nonce(params)
    return params if secret.to_s.empty? || !params.is_a?(Hash)

    auth = params[:auth] || params["auth"]
    return params unless auth.is_a?(Hash)
    nonces = [params, auth].flat_map { |values| values.values_at(:nonce, "nonce") }
    return params unless nonces.all? { |nonce| nonce.to_s.empty? }

    params.reject { |name, _| name.to_s == "nonce" }.merge(nonce: SecureRandom.uuid)
  end

  #
  # Wraps a request's result in a Transloadit::Response.
  #
  def request!(&request)
    response = yield
    Transloadit::Response.new(
      body: response.body,
      headers: response.headers,
      status: response.status
    )
  rescue Faraday::Error
    raise Transloadit::Exception::RequestFailed, "Transloadit request failed"
  end

  #
  # Computes the HMAC digest of the params hash, if a secret was given to the
  # instance.
  #
  # @param  [String] params the JSON encoded payload to sign
  # @return [String] the HMAC signature for the params
  #
  def signature(params)
    "sha384:" + self.class._hmac(secret, params) if secret.to_s.length > 0
  end
end
