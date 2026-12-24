require "transloadit"

require "faraday"
require "faraday/multipart"
require "mime/types"
require "openssl"

#
# Wraps requests to the Transloadit API. Ensures all API requests return a
# parsed Transloadit::Response, and abstracts away finding a lightly-used
# instance on startup.
#
class Transloadit::Request
  # The default Transloadit API endpoint.
  API_ENDPOINT = URI.parse("https://api2.transloadit.com/")

  # Default trusted host patterns for Assembly URLs and signed requests to full URLs.
  # Development domains such as "*.transloadit.dev" and "*.transloadit.work"
  # are opt-in and must be added explicitly to {.trusted_hosts=}.
  DEFAULT_TRUSTED_HOSTS = ["*.transloadit.com".freeze].freeze

  # Valid DNS hostname label (RFC 1123, ASCII).
  HOSTNAME_LABEL_PATTERN = /\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z/
  private_constant :HOSTNAME_LABEL_PATTERN

  # Valid TCP port string without leading zeroes.
  PORT_PATTERN = /\A[1-9]\d{0,4}\z/
  private_constant :PORT_PATTERN

  # Assembly URLs at the Transloadit API.
  ASSEMBLY_URL_PATTERN =
    %r{\Ahttps?://(?<host>api2(?:[-.](?<name>[a-z0-9-]+))?\.transloadit\.com)(?<path>/assemblies/[a-z0-9]{32})\z}
  private_constant :ASSEMBLY_URL_PATTERN

  # Assembly URLs at a host added to {.trusted_hosts}.
  CONFIGURED_ASSEMBLY_URL_PATTERN =
    %r{\Ahttps://(?<host>[^/?#@:]+)(?::(?<port>[1-9]\d{0,4}))?/assemblies/[a-z0-9]{32}\z}
  private_constant :CONFIGURED_ASSEMBLY_URL_PATTERN

  # The default headers to send to the API.
  API_HEADERS = {"Transloadit-Client" => "ruby-sdk:#{Transloadit::VERSION}"}

  # The HMAC algorithm used for calculation request signatures.
  HMAC_ALGORITHM = OpenSSL::Digest.new("sha384")

  class << self
    # @return [Array<String>] frozen list of trusted host patterns
    def trusted_hosts
      return @trusted_hosts if defined?(@trusted_hosts) && !@trusted_hosts.nil?
      return superclass.trusted_hosts if superclass.respond_to?(:trusted_hosts)

      DEFAULT_TRUSTED_HOSTS
    end

    # Sets the trusted host patterns for Assembly URLs and signed requests to full
    # URLs. These need HTTPS. Unsigned requests to full URLs do not use this list.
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

    private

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
  end

  # @return [String] the API endpoint for the request
  attr_reader :url

  # @return [String] the authentication secret to sign the request with
  attr_accessor :secret

  #
  # Prepares a request against an endpoint URL, optionally with an encryption
  # secret. If only a path is passed, the API will automatically determine the
  # best server to use. If a full URL is given, the host provided will be
  # used. Together with a secret, a full URL must use HTTPS at one of the
  # trusted hosts, or the scheme and host of a replaced {API_ENDPOINT}.
  # Otherwise, performing the request raises an +ArgumentError+.
  #
  # @param [String] url    the API endpoint
  # @param [String] secret an optional secret with which to sign the request
  # @param [Enumerable<String>, nil] trusted_hosts used instead of {.trusted_hosts} for this request
  #
  def initialize(url, secret = nil, trusted_hosts: nil)
    @trusted_hosts = self.class.send(:_normalize_trusted_hosts, trusted_hosts) unless trusted_hosts.nil?
    self.url = URI.parse(url.to_s)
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
      api.get(url.path + to_query(params), nil, API_HEADERS)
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
      api.delete(url.path) do |request|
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
      api.post(url.path, to_payload(payload), API_HEADERS)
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
      api.put(url.path, to_payload(payload), API_HEADERS)
    end
  end

  #
  # @return [String] a human-readable version of the prepared Request
  #
  def inspect
    url.to_s.inspect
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

  #
  # Returns the URL at which to request an Assembly. Accepts Transloadit API
  # hosts, always over HTTPS and as api2-<name> instead of api2.<name>, hosts
  # added to {.trusted_hosts}, and the host of a replaced {API_ENDPOINT}.
  #
  # @param  [String] url    the Assembly URL from a response
  # @return [String]        the URL to request
  # @raise  [ArgumentError] if the URL is anything else
  #
  def self._assembly_url(url)
    url = url.to_s
    if (match = ASSEMBLY_URL_PATTERN.match(url))
      # The certificate covers api2-<name>, but not api2.<name>.
      host = ["api2", match[:name]].compact.join("-") + ".transloadit.com"
      return "https://#{host}#{match[:path]}" if trusted_host?(host) || trusted_host?(match[:host])
    elsif (match = CONFIGURED_ASSEMBLY_URL_PATTERN.match(url))
      # The default hosts must match the stricter pattern above.
      port = (match[:port] || URI::HTTPS::DEFAULT_PORT).to_i
      return url if trusted_host?(match[:host], port: port, trusted_hosts: trusted_hosts - DEFAULT_TRUSTED_HOSTS)
    end

    if _api_endpoint_replaced?
      endpoint_port = "(?::#{API_ENDPOINT.port})?" unless API_ENDPOINT.port == API_ENDPOINT.default_port
      match = %r{\Ahttps?://#{Regexp.escape(API_ENDPOINT.host)}#{endpoint_port}(?<path>/assemblies/[a-z0-9]{32})\z}.match(url)
      return "#{API_ENDPOINT.scheme}://#{API_ENDPOINT.host}#{match[:path]}" if match
    end

    raise ArgumentError, "Invalid Assembly URL"
  end

  # @return [Boolean] whether an app or test replaced {API_ENDPOINT} with another host
  def self._api_endpoint_replaced?
    API_ENDPOINT.host != "api2.transloadit.com"
  end

  protected

  attr_writer :url

  #
  # Checks the URL of a request that will be signed.
  #
  # @raise [ArgumentError] if it is a full URL that is not trusted
  #
  def check_signed_url!
    return if secret.to_s.empty?
    # The HTTP client can read a path that starts with two slashes as a host.
    return if !url.path.to_s.start_with?("//") && (url.host.nil? || trusted_url? || api_endpoint_url?)

    raise ArgumentError, "Signed requests need an HTTPS URL at one of the trusted hosts"
  end

  def trusted_url?
    url.scheme == "https" && url.userinfo.nil? &&
      self.class.trusted_host?(url.host, port: url.port, trusted_hosts: @trusted_hosts)
  end

  def api_endpoint_url?
    self.class._api_endpoint_replaced? &&
      url.scheme == API_ENDPOINT.scheme && url.userinfo.nil? && url.host.casecmp?(API_ENDPOINT.host) &&
      [url.default_port, API_ENDPOINT.port].include?(url.port)
  end

  #
  # Retrieves the current API endpoint. If the URL of the request contains a
  # hostname, then the hostname is used as the base endpoint of the API.
  # Otherwise uses the class-level API base.
  #
  # @return [Faraday::Connection] the API endpoint for this instance
  #
  def api
    @api ||= case url.host
    when String
      # Other requests ignore the port, as in earlier 4.x versions.
      port = ":#{url.port}" if url.port != url.default_port && trusted_url?
      connection_for("#{url.scheme}://#{url.host}#{port}")
    else connection_for("#{API_ENDPOINT.scheme}://#{API_ENDPOINT.host}")
    end
  end

  def connection_for(base_url)
    Faraday.new(url: base_url) do |connection|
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
      params: MultiJson.dump(payload[:params])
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

    params_in_json = MultiJson.dump(params)
    uri_params = URI.encode_www_form_component(params_in_json)

    params = {
      params: uri_params,
      signature: signature(params_in_json)
    }

    "?" + params.map { |k, v| "#{k}=#{v}" if v }.compact.join("&")
  end

  #
  # Wraps a request's result in a Transloadit::Response.
  #
  def request!(&request)
    check_signed_url!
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
