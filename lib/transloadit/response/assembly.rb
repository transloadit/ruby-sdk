require "transloadit"
require "securerandom"
require "timeout"
require "uri"

module Transloadit::Response::Assembly
  # @return [Transloadit, nil] the client used to authenticate Assembly actions
  attr_accessor :transloadit

  def reload!(timeout: nil)
    url = _validated_status_url
    replace Transloadit::Request.new(url, timeout: timeout).get
  end

  def cancel!
    url = _validated_status_url
    return replace Transloadit::Request.new(url).delete unless transloadit

    auth = transloadit.to_hash
    # Separate cancellation attempts must not produce the same signed payload.
    auth[:nonce] = SecureRandom.uuid unless transloadit.secret.to_s.empty?
    replace Transloadit::Request.new(url, transloadit.secret)
      .delete(params: {auth: auth})
  end

  def aborted?
    _field("ok") == "REQUEST_ABORTED"
  end

  def canceled?
    _field("ok") == "ASSEMBLY_CANCELED"
  end

  def completed?
    _field("ok") == "ASSEMBLY_COMPLETED"
  end

  def error?
    !_field("error").nil?
  end

  def executing?
    _field("ok") == "ASSEMBLY_EXECUTING"
  end

  def replaying?
    _field("ok") == "ASSEMBLY_REPLAYING"
  end

  def finished?
    aborted? || canceled? || completed? || (error? && !status_rate_limit?)
  end

  def uploading?
    _field("ok") == "ASSEMBLY_UPLOADING"
  end

  def rate_limit?
    _field("error") == "RATE_LIMIT_REACHED"
  end

  def status_rate_limit?
    _field("error") == "ASSEMBLY_STATUS_FETCHING_RATE_LIMIT_REACHED"
  end

  # Seconds to wait before retrying: the API's info.retryIn, else a numeric
  # Retry-After header, else 0.
  def wait_time
    info = _field("info")
    retry_in = _lookup_key(info, "retryIn")
    return retry_in if _finite_real?(retry_in) && retry_in >= 0

    retry_after = headers[:retry_after].to_s.strip
    retry_after.match?(/\A\d+\z/) ? retry_after.to_i : 0
  end

  def replace(other)
    begin
      _remember_status_url
    rescue Transloadit::Exception::InvalidResponse
      # Ignore malformed previous body so replacement can still succeed.
    end
    super
  end

  # Status rate-limit responses omit this URL, so retain a validated HTTPS URL
  # across reloads and response replacements.
  def assembly_ssl_url
    _remember_status_url
  end

  DEFAULT_RELOAD_TRIES = 600
  DEFAULT_RELOAD_INTERVAL = 1.0
  DEFAULT_RELOAD_MAX_INTERVAL = 8.0
  NORMAL_BACKOFF_FACTOR = 1.5
  THROTTLE_BACKOFF_FACTOR = 2.0

  # Polls the Assembly status URL until it reaches a terminal state.
  #
  # @param [Hash] options polling options
  # @option options [Integer, nil] :tries maximum number of reload attempts
  #   (defaults to 600 when :timeout is not provided)
  # @option options [Numeric, nil] :timeout monotonic wall-clock deadline in seconds
  # @option options [Numeric] :interval initial sleep interval in seconds (default 1.0)
  # @option options [Numeric] :max_interval maximum backoff interval in seconds (default 8.0)
  # @return [Transloadit::Response] self once finished
  # @raise [Transloadit::Exception::ReloadLimitReached] when :tries is exhausted
  # @raise [Transloadit::Exception::ReloadTimeout] when :timeout is exceeded
  def reload_until_finished!(options = {})
    tries, timeout, interval, max_interval = _parse_reload_options(options)
    deadline = timeout ? _monotonic_time + timeout : nil
    return self if finished?

    current_interval = interval
    attempts = 0

    loop do
      if tries && attempts >= tries
        raise Transloadit::Exception::ReloadLimitReached
      end

      delay = status_rate_limit? ? [current_interval, wait_time].max : current_interval

      if deadline
        remaining = _remaining_time(deadline)
        if remaining <= 0
          raise Transloadit::Exception::ReloadTimeout.new(response: self, timeout: timeout)
        elsif delay >= remaining
          raise Transloadit::Exception::ReloadTimeout.new(
            "reload_until_finished! cannot wait #{delay} seconds for the next poll within the remaining #{remaining.round(3)} seconds of the #{timeout}-second timeout. This is not a rate limit and you may continue to poll for updates.",
            response: self,
            timeout: timeout
          )
        end
      end

      sleep(delay)

      if deadline
        remaining = _remaining_time(deadline)
        if remaining <= 0
          raise Transloadit::Exception::ReloadTimeout.new(response: self, timeout: timeout)
        end
        _reload_with_deadline!(remaining, deadline, timeout)
      else
        reload!
      end

      attempts += 1
      return self if finished?

      if deadline && _remaining_time(deadline) <= 0
        raise Transloadit::Exception::ReloadTimeout.new(response: self, timeout: timeout)
      end

      factor = status_rate_limit? ? THROTTLE_BACKOFF_FACTOR : NORMAL_BACKOFF_FACTOR
      current_interval = [current_interval * factor, max_interval].min
    end
  end

  private

  def _assembly_body
    parsed = body
    return parsed if _mapping?(parsed)

    raise Transloadit::Exception::InvalidResponse.new(status: status, raw_body: raw_body)
  end

  def _field(name)
    _lookup_key(_assembly_body, name)
  end

  def _mapping?(object)
    return true if object.is_a?(Hash)

    object.respond_to?(:[]) &&
      !object.is_a?(Array) &&
      !object.is_a?(String) &&
      !object.is_a?(Numeric) &&
      !object.is_a?(Symbol)
  end

  def _lookup_key(object, name)
    return nil unless _mapping?(object)

    key = name.to_s
    if object.is_a?(Hash)
      object.key?(key) ? object[key] : object[key.to_sym]
    else
      value = object[key]
      return value unless value.nil?

      begin
        object[key.to_sym]
      rescue TypeError, NoMethodError
        nil
      end
    end
  end

  def _remember_status_url
    return @assembly_ssl_url if @assembly_ssl_url

    url = _field("assembly_ssl_url")
    @assembly_ssl_url = url.dup.freeze if _valid_status_url?(url)
  end

  def _validated_status_url
    url = assembly_ssl_url
    unless url
      raise ArgumentError, "Assembly response does not include a valid HTTPS status URL"
    end

    url
  end

  def _valid_status_url?(url)
    return false unless url.is_a?(String) && !url.empty? && url.ascii_only?

    uri = URI.parse(url)
    _, userinfo, host = URI.split(url)
    uri.is_a?(URI::HTTPS) &&
      !host.to_s.empty? &&
      userinfo.nil? &&
      uri.port == URI::HTTPS::DEFAULT_PORT &&
      uri.query.nil? &&
      uri.fragment.nil? &&
      uri.path.match?(%r{\A/assemblies/(?!\.{1,2}\z)[^/%]+\z})
  rescue URI::Error
    false
  end

  def _parse_reload_options(options)
    raise ArgumentError, "options must be a Hash" unless options.is_a?(Hash)

    timeout = options[:timeout]
    if !timeout.nil? && !(_finite_real?(timeout) && timeout >= 0)
      raise ArgumentError, "timeout must be a non-negative number"
    end

    tries = options[:tries]
    if tries.nil?
      tries = DEFAULT_RELOAD_TRIES if timeout.nil?
    elsif !(tries.is_a?(Integer) && tries >= 0)
      raise ArgumentError, "tries must be a non-negative integer"
    end

    raw_interval = options[:interval]
    raw_max_interval = options[:max_interval]

    if !raw_interval.nil? && !(_finite_real?(raw_interval) && raw_interval > 0)
      raise ArgumentError, "interval must be a positive number"
    end
    if !raw_max_interval.nil? && !(_finite_real?(raw_max_interval) && raw_max_interval > 0)
      raise ArgumentError, "max_interval must be a positive number"
    end

    if raw_interval && raw_max_interval
      if raw_max_interval < raw_interval
        raise ArgumentError, "max_interval must be greater than or equal to interval"
      end
      interval = raw_interval
      max_interval = raw_max_interval
    elsif raw_interval
      interval = raw_interval
      max_interval = [DEFAULT_RELOAD_MAX_INTERVAL, interval].max
    elsif raw_max_interval
      max_interval = raw_max_interval
      interval = [DEFAULT_RELOAD_INTERVAL, max_interval].min
    else
      interval = DEFAULT_RELOAD_INTERVAL
      max_interval = DEFAULT_RELOAD_MAX_INTERVAL
    end

    [tries, timeout, interval, max_interval]
  end

  def _finite_real?(value)
    value.is_a?(Numeric) && value.real? && value.finite?
  end

  def _monotonic_time
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  def _remaining_time(deadline)
    deadline - _monotonic_time
  end

  def _reload_with_deadline!(remaining, deadline, timeout)
    reload!(timeout: remaining)
  rescue Transloadit::Exception::RequestFailed => error
    if _timeout_error?(error) && _remaining_time(deadline) <= 0
      raise Transloadit::Exception::ReloadTimeout.new(response: self, timeout: timeout)
    end
    raise
  end

  def _timeout_error?(error)
    cause = error.cause
    return true if defined?(Faraday::TimeoutError) && cause.is_a?(Faraday::TimeoutError)

    root = cause&.cause
    root.is_a?(Timeout::Error) || root.is_a?(Errno::ETIMEDOUT)
  end
end
