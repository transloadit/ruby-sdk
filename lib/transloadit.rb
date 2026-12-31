require "multi_json"
require "date"
require "json"
require "openssl"
require "securerandom"
require "uri"

#
# Implements the Transloadit REST API in Ruby. Check the {file:README.md README}
# for usage instructions.
#
class Transloadit
  autoload :ApiModel, "transloadit/api_model"
  autoload :Assembly, "transloadit/assembly"
  autoload :Exception, "transloadit/exception"
  autoload :JsonParser, "transloadit/json_parser"
  autoload :Request, "transloadit/request"
  autoload :Response, "transloadit/response"
  autoload :SmartCDN, "transloadit/smart_cdn"
  autoload :Step, "transloadit/step"
  autoload :Template, "transloadit/template"
  autoload :VERSION, "transloadit/version"

  # @return [String] your Transloadit auth key
  attr_accessor :key

  # @return [String] your Transloadit auth secret, for signing requests
  attr_accessor :secret

  # @return [Integer] the duration in seconds that signed API requests
  #   generated from this instance remain valid
  attr_accessor :duration

  attr_accessor :max_size

  # @return [Hash] the frozen timeouts used for every request of this instance
  attr_reader :request_options

  #
  # Creates a new instance of the Transloadit API.
  #
  # @param [Hash] options a hash of options, which can be any of:
  # @option options [String] :key your auth key from the
  #   {credentials}[https://transloadit.com/accounts/credentials] page
  #   (required)
  # @option options [String] :secret your auth secret from the
  #   {credentials}[https://transloadit.com/accounts/credentials] page, for
  #   signing requests (optional)
  # @option options [Hash] :request_options timeouts in seconds for every
  #   request of this instance: :open_timeout, :read_timeout, :write_timeout,
  #   and :timeout for those not given; none limits the total request time
  #   (optional)
  #
  def initialize(options = {})
    self.key = options[:key]
    self.secret = options[:secret]
    self.duration = options[:duration] || 5 * 60
    self.max_size = options[:max_size]
    # Load the HTTP client only when there are options to check.
    @request_options = if options[:request_options].nil?
      {}.freeze
    else
      Transloadit::Request._normalize_request_options(options[:request_options])
    end

    _ensure_key_provided
  end

  #
  # Creates a Transloadit::Step describing a step in an upload assembly.
  #
  # @param  [String] name  the name to give the step
  # @param  [String] robot the robot to use in this step (e.g., '/image/resize')
  # @param  [Hash]   options a hash of options to customize the robot's
  #   operation; see the {online documentation}[https://transloadit.com/docs/building-assembly-instructions]
  #   for robot-specific options
  # @return [Step]   the created Step
  #
  def step(name, robot, options = {})
    Transloadit::Step.new(name, robot, options)
  end

  #
  # Creates a Transloadit::Assembly ready to be sent to the REST API.
  #
  # @param [Hash] options additional parameters to send with the assembly
  #   submission; for a full list of parameters, see the official
  #   documentation on {templates}[https://transloadit.com/docs/templates].
  # @option options [Step, Array<Step>] :steps the steps to perform in this
  #   assembly
  # @option options [String] :notify_url A URL to be POSTed when the assembly
  #   has finished processing
  # @option options [String] :template_id the ID of a
  #   {template}[https://transloadit.com/templates] to use instead of
  #   specifying options here directly
  # @option options [Hash] :fields custom metadata, retained as typed JSON;
  #   passing upload IOs here is deprecated in favor of :uploads
  # @option options [Hash<String, IO>] :uploads named multipart uploads, kept
  #   separate from the signed JSON Instructions
  #
  def assembly(options = {})
    Transloadit::Assembly.new(self, options)
  end

  # Signs server-chosen Assembly instructions for browser uploads. Pass the
  # returned params string to the uploader unchanged.
  #
  # @param [String, nil] template_id the Template ID
  # @param [Hash, Step, Array, nil] steps the Assembly steps
  # @param [String, nil] notify_url the notification URL
  # @param [Hash, nil] fields custom Assembly metadata
  # @param [String, nil] expires the auth expiry timestamp, defaulting to the client's duration
  # @param [String, nil] nonce a unique request value, defaulting to a new UUID
  # @param [String] algorithm the request signature algorithm
  # @return [Hash] the params JSON string and its prefixed HMAC signature
  # @raise [Transloadit::Exception::MissingSecret] if the client has no Auth Secret
  def signed_assembly_params(
    template_id: nil, steps: nil, notify_url: nil, fields: nil,
    expires: nil, nonce: nil, algorithm: "sha384"
  )
    unless secret.is_a?(String) && !secret.empty?
      raise Transloadit::Exception::MissingSecret, "An Auth Secret is required to sign Assembly params"
    end
    unless %w[sha1 sha256 sha384 sha512].include?(algorithm)
      raise ArgumentError, "Unsupported Assembly signature algorithm"
    end
    if fields&.any? { |_, value| value.respond_to?(:read) }
      raise ArgumentError, "Signed Assembly fields must contain metadata. Pass files to the browser uploader."
    end

    instructions = assembly(
      template_id: template_id, steps: steps, notify_url: notify_url,
      fields: fields, nonce: nonce || SecureRandom.uuid
    ).to_hash
    instructions[:auth][:expires] = expires unless expires.nil?
    # Multipart form encoders can normalize line endings in pretty-printed JSON.
    params = JSON.generate(instructions)
    {params: params, signature: "#{algorithm}:#{OpenSSL::HMAC.hexdigest(algorithm, secret, params)}"}
  end

  #
  # Creates a Transloadit::Template instance ready to interact with its corresponding REST API.
  #
  # See the Transloadit {documentation}[https://transloadit.com/docs/api-docs/#template-api]
  # for further information on Templates and available endpoints.
  #
  def template(options = {})
    Transloadit::Template.new(self, options)
  end

  #
  # Gets user billing reports for specified month and year.
  # Defaults to current month or year if corresponding param is not specified.
  #
  # @param [Integer] month the month for which billing reports should be retrieved.
  #   defaults to current month if not specified.
  # @param [Integer] year the year for which billing reports should be retrieved.
  #   defaults to current year if not specified.
  #
  def bill(month = Date.today.month, year = Date.today.year)
    raise ArgumentError, "month is required" if month.nil?

    # convert month to 2 digit format
    month = format "%02d", month
    path = "bill/#{Transloadit::Request._escape_path_segment(year)}-#{Transloadit::Request._escape_path_segment(month)}"

    Transloadit::Request.new(path, secret, request_options: request_options).get({auth: to_hash})
  end

  #
  # @return [String] a human-readable version of the Transloadit.
  #
  def inspect
    to_hash.inspect
  end

  #
  # @return [Hash] a Transloadit-compatible Hash of the instance's contents
  #
  def to_hash
    result = {key: key}
    result.update(max_size: max_size) unless max_size.nil?
    result.update(expires: _generate_expiry) unless secret.nil?
    result
  end

  #
  # @return [String] JSON-encoded String containing the object's hash contents
  #
  def to_json
    MultiJson.dump(to_hash)
  end

  #
  # Verifies an Assembly notification before parsing its status. Pass the received
  # form fields unchanged: reserializing the JSON changes the signed bytes.
  #
  # @param [Hash] fields the transloadit and signature notification form fields
  # @param [String, nil] header_signature the Transloadit-Signature header
  # @param [String, nil] algorithm require a header signed with sha256 or sha384
  # @return [Hash] the verified Assembly status
  # @raise [Transloadit::Exception::MissingSecret] if the client has no Auth Secret
  # @raise [Transloadit::Exception::InvalidSignature] if authentication fails
  # @raise [Transloadit::Exception::InvalidNotification] if the authenticated JSON lacks a status code
  # @raise [MultiJson::ParseError] if the authenticated body contains invalid JSON
  #
  def verify_notification!(fields = nil, header_signature: nil, algorithm: nil, **form_fields)
    raise Transloadit::Exception::MissingSecret unless secret.is_a?(String) && !secret.empty?
    unless algorithm.nil? || %w[sha256 sha384].include?(algorithm)
      raise ArgumentError, "Notification header algorithm must be sha256 or sha384"
    end

    # Preserve calls that pass the form fields as keyword arguments.
    if fields.nil?
      unless (form_fields.keys - %i[transloadit signature] - %w[transloadit signature]).empty?
        raise ArgumentError, "Unexpected notification verification keyword"
      end
      fields = form_fields
    elsif !form_fields.empty?
      raise ArgumentError, "Pass notification form fields as a hash or as keywords"
    end
    raise Transloadit::Exception::InvalidSignature unless fields.is_a?(Hash)

    payload = fields["transloadit"] || fields[:transloadit]
    raise Transloadit::Exception::InvalidSignature unless payload.is_a?(String)

    if header_signature.nil? && algorithm.nil?
      signature = fields["signature"] || fields[:signature]
      match = /\A(?:sha1:)?([0-9a-f]{40})\z/.match(signature.b) if signature.is_a?(String)
      digest_algorithm = "sha1"
    else
      match = /\A(sha256|sha384):([0-9a-f]{64,96})\z/.match(header_signature.b) if header_signature.is_a?(String)
      digest_algorithm = match[1] if match
      unless algorithm.nil? || algorithm == digest_algorithm
        raise Transloadit::Exception::InvalidSignature
      end
    end
    raise Transloadit::Exception::InvalidSignature unless match

    received = match[-1]
    expected = OpenSSL::HMAC.hexdigest(digest_algorithm, secret, payload)
    unless expected.bytesize == received.bytesize && OpenSSL.fixed_length_secure_compare(expected, received)
      raise Transloadit::Exception::InvalidSignature
    end

    status = JsonParser.load(payload)
    # The webhook schema allows a missing or null Assembly ID. The status code
    # distinguishes a status from other signed JSON, including instructions.
    if status.is_a?(Hash) && status.values_at("ok", "error", :ok, :error).any? { |code| code.is_a?(String) && !code.empty? }
      return status
    end
    raise Transloadit::Exception::InvalidNotification, "Expected an Assembly status with an ok or error code"
  end

  # @param workspace [String] Workspace slug
  # @param template [String] Template slug or template ID
  # @param input [String] Input value that is provided as `${fields.input}` in the template
  # @param url_params [Hash] Additional parameters for the URL query string (optional)
  # @param expire_at_ms [Integer] Expiration time as Unix timestamp in milliseconds (optional)
  # @return [String] Signed Smart CDN URL
  def signed_smart_cdn_url(
    workspace:,
    template:,
    input:,
    expire_at_ms: nil,
    url_params: {}
  )
    raise ArgumentError, "workspace is required" if workspace.nil? || workspace.empty?
    raise ArgumentError, "template is required" if template.nil? || template.empty?
    raise ArgumentError, "input is required" if input.nil?

    workspace_slug = _encode_uri_component(workspace)
    template_slug = _encode_uri_component(template)
    input_field = _encode_uri_component(input)

    expire_at = expire_at_ms || (Time.now.to_i * 1000 + 60 * 60 * 1000) # 1 hour default

    query_params = {}
    url_params.each do |key, value|
      next if value.nil?
      Array(value).each do |val|
        next if val.nil?
        (query_params[_to_utf8(key.to_s)] ||= []) << _to_utf8(val.to_s)
      end
    end

    query_params["auth_key"] = [key]
    query_params["exp"] = [expire_at.to_s]
    query_params.delete("sig") # added below

    # Sort by UTF-16 code units, like URLSearchParams in JavaScript
    sorted_params = query_params.sort_by do |key, _|
      key.encode(Encoding::UTF_16BE, invalid: :replace, undef: :replace).b
    end.flat_map do |key, values|
      values.map { |v| URI.encode_www_form([[key, v]]) }
    end.join("&")

    string_to_sign = "#{workspace_slug}/#{template_slug}/#{input_field}?#{sorted_params}"

    signature = OpenSSL::HMAC.hexdigest("sha256", secret, string_to_sign)

    final_params = "#{sorted_params}&sig=#{URI.encode_www_form_component("sha256:#{signature}")}"
    "https://#{workspace_slug}.tlcdn.com/#{template_slug}/#{input_field}?#{final_params}"
  end

  private

  #
  # Raises an ArgumentError if no {#key} has been assigned.
  #
  def _ensure_key_provided
    unless key
      raise ArgumentError, "an authentication key must be provided"
    end
  end

  #
  # Escapes a path segment like encodeURIComponent in JavaScript.
  #
  # @param  [String] value the unescaped segment
  # @return [String] the escaped segment
  #
  def _encode_uri_component(value)
    _to_utf8(value).b.gsub(/[^A-Za-z0-9\-._~!*'()]/n) { |byte| format("%%%02X", byte.ord) }
  end

  #
  # Converts a string to UTF-8. Reads a binary string as UTF-8.
  #
  # @param  [String] value the string to convert
  # @return [String] the string in UTF-8
  #
  def _to_utf8(value)
    return value.dup.force_encoding(Encoding::UTF_8) if value.encoding == Encoding::BINARY
    value.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
  end

  #
  # Generates an API-compatible request expiration timestamp. Uses the
  # current instance's duration.
  #
  # @return [String] an API-compatible timestamp
  #
  def _generate_expiry
    (Time.now + duration).utc.strftime("%Y/%m/%d %H:%M:%S+00:00")
  end
end
