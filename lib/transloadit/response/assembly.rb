require "transloadit"
require "securerandom"
require "timeout"

module Transloadit::Response::Assembly
  # @return [Transloadit, nil] the client used to authenticate Assembly actions
  attr_accessor :transloadit

  def reload!(timeout: nil, &_ignored)
    replace Transloadit::Request.new(_validated_status_url, timeout: timeout).get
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
    _status_code?(_field("error"))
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
    retry_in = _lookup_key(info, "retryIn") if _mapping?(info)
    return retry_in if _finite_real?(retry_in) && retry_in >= 0

    retry_after = headers[:retry_after].to_s.strip
    retry_after.match?(/\A\d+\z/) ? retry_after.to_i : 0
  end

  def replace(other)
    begin
      assembly_ssl_url unless @assembly_ssl_url
    rescue Transloadit::Exception::InvalidResponse
      # Ignore malformed previous body so replacement can still succeed.
    end
    super
  end

  # Status rate-limit responses omit this URL, so retain a validated HTTPS URL
  # across reloads and response replacements.
  def assembly_ssl_url
    url = @assembly_ssl_url || _field("assembly_ssl_url")
    return unless _valid_status_url?(url)

    @assembly_ssl_url ||= url.dup.freeze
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
  # @raise [Transloadit::Exception::InvalidResponse] when neither +ok+ nor +error+ is a nonblank string
  def reload_until_finished!(options = {})
    tries, timeout, interval, max_interval = _parse_reload_options(options)
    deadline = timeout ? _monotonic_time + timeout : nil
    return self if _poll_finished?

    current_interval = interval
    attempts = 0

    loop do
      if tries && attempts >= tries
        raise Transloadit::Exception::ReloadLimitReached
      end

      delay = status_rate_limit? ? [current_interval, wait_time].max : current_interval

      if deadline
        remaining = _remaining_time!(deadline, timeout)
        if delay >= remaining
          raise Transloadit::Exception::ReloadTimeout.new(
            "reload_until_finished! cannot wait #{delay} seconds for the next poll within the remaining #{remaining.round(3)} seconds of the #{timeout}-second timeout. This is not a rate limit and you may continue to poll for updates.",
            response: self,
            timeout: timeout
          )
        end
      end

      sleep(delay)

      deadline ? _reload_with_deadline!(deadline, timeout) : reload!

      attempts += 1
      return self if _poll_finished?
      _remaining_time!(deadline, timeout) if deadline

      factor = status_rate_limit? ? THROTTLE_BACKOFF_FACTOR : NORMAL_BACKOFF_FACTOR
      current_interval = [current_interval * factor, max_interval].min
    end
  end

  private

  def _status_code?(value)
    value.is_a?(String) && value.match?(/[^[:space:]]/)
  end

  def _poll_finished?
    return finished? if _status_code?(_field("ok")) || error?

    raise Transloadit::Exception::InvalidResponse.new(status: status, raw_body: raw_body)
  end

  def _field(name)
    parsed = body
    return _lookup_key(parsed, name) if _mapping?(parsed)

    raise Transloadit::Exception::InvalidResponse.new(status: status, raw_body: raw_body)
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
    return nil if object.is_a?(Struct) && !object.members.include?(name.to_sym)

    value = _read_key(object, name)
    return value unless value.nil?

    begin
      _read_key(object, name.to_sym)
    rescue TypeError
      # Some MultiJson object classes only accept string keys.
      nil
    end
  end

  def _read_key(object, key)
    object.is_a?(Hash) ? object.fetch(key, nil) : object[key]
  end

  def _validated_status_url
    url = assembly_ssl_url
    unless url
      raise ArgumentError, "Assembly response does not include a valid HTTPS status URL"
    end

    url
  end

  def _valid_status_url?(url)
    return false unless url.is_a?(String)

    uri = Transloadit::Request.validate_absolute_url(url)
    uri.query.nil? && uri.fragment.nil? && uri.path.match?(%r{\A/assemblies/(?!\.{1,2}\z)[^/%]+\z})
  rescue ArgumentError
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

    interval = options[:interval]
    max_interval = options[:max_interval]
    if !interval.nil? && !(_finite_real?(interval) && interval > 0)
      raise ArgumentError, "interval must be a positive number"
    end
    if !max_interval.nil? && !(_finite_real?(max_interval) && max_interval > 0)
      raise ArgumentError, "max_interval must be a positive number"
    end

    interval ||= [DEFAULT_RELOAD_INTERVAL, max_interval].compact.min
    max_interval ||= [DEFAULT_RELOAD_MAX_INTERVAL, interval].max
    raise ArgumentError, "max_interval must be greater than or equal to interval" if max_interval < interval

    [tries, timeout, interval, max_interval]
  end

  def _finite_real?(value)
    value.is_a?(Numeric) && value.real? && value.finite?
  end

  def _monotonic_time
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  def _remaining_time!(deadline, timeout)
    remaining = deadline - _monotonic_time
    raise Transloadit::Exception::ReloadTimeout.new(response: self, timeout: timeout) if remaining <= 0

    remaining
  end

  def _reload_with_deadline!(deadline, timeout)
    remaining_time = -> { _remaining_time!(deadline, timeout) }
    remaining_time.call
    replace Transloadit::Request.new(_validated_status_url, remaining_time: remaining_time).get
  rescue Transloadit::Exception::RequestFailed => error
    _remaining_time!(deadline, timeout) if _timeout_error?(error)
    raise
  end

  def _timeout_error?(error)
    cause = error.cause
    return true if defined?(Faraday::TimeoutError) && cause.is_a?(Faraday::TimeoutError)

    root = cause&.cause
    root.is_a?(Timeout::Error) || root.is_a?(Errno::ETIMEDOUT)
  end
end
