require "transloadit"
require "securerandom"
require "timeout"

module Transloadit::Response::Assembly
  # @return [Transloadit, nil] the client used to authenticate Assembly actions
  attr_accessor :transloadit

  def reload!
    replace Transloadit::Request.new(_validated_status_url, request_options: transloadit&.request_options).get
  end

  def cancel!
    url = _validated_status_url
    return replace Transloadit::Request.new(url).delete unless transloadit

    auth = transloadit.to_hash
    # Separate cancellation attempts must not produce the same signed payload.
    auth[:nonce] = SecureRandom.uuid unless transloadit.secret.to_s.empty?
    replace Transloadit::Request.new(url, transloadit.secret, request_options: transloadit.request_options)
      .delete(params: {auth: auth})
  end

  def aborted?
    self["ok"] == "REQUEST_ABORTED"
  end

  def canceled?
    self["ok"] == "ASSEMBLY_CANCELED"
  end

  def completed?
    self["ok"] == "ASSEMBLY_COMPLETED"
  end

  def error?
    self["error"] != nil
  end

  def executing?
    self["ok"] == "ASSEMBLY_EXECUTING"
  end

  def replaying?
    self["ok"] == "ASSEMBLY_REPLAYING"
  end

  def finished?
    aborted? || canceled? || completed? || (error? && !status_rate_limit?)
  end

  def uploading?
    self["ok"] == "ASSEMBLY_UPLOADING"
  end

  def rate_limit?
    self["error"] == "RATE_LIMIT_REACHED"
  end

  def status_rate_limit?
    self["error"] == "ASSEMBLY_STATUS_FETCHING_RATE_LIMIT_REACHED"
  end

  # Seconds to wait before retrying: the API's info.retryIn, else a numeric
  # Retry-After header, else 0.
  def wait_time
    info = self["info"]
    retry_in = info["retryIn"] if info.is_a?(Hash)
    return retry_in if retry_in.is_a?(Numeric) && retry_in >= 0

    retry_after = headers[:retry_after].to_s.strip
    retry_after.match?(/\A\d+\z/) ? retry_after.to_i : 0
  end

  def replace(other)
    assembly_ssl_url
    super
  end

  # Status rate-limit responses omit this URL, so retain it across reloads.
  def assembly_ssl_url
    @assembly_ssl_url ||= self["assembly_ssl_url"]
  end

  DEFAULT_RELOAD_TRIES = 600

  def reload_until_finished!(options = {})
    tries, timeout, interval, max_interval = _poll_options(options)
    budget = _poll_budget(timeout) if timeout
    return self if finished?

    loop do
      raise Transloadit::Exception::ReloadLimitReached if tries == 0

      delay = status_rate_limit? ? [interval, wait_time].max : interval
      budget&.call(delay)
      sleep(delay)
      budget ? _reload_with_budget!(budget) : reload!
      return self if finished?

      budget&.call
      tries -= 1 if tries
      interval = [interval * (status_rate_limit? ? 2 : 1.5), max_interval].min
    end
  end

  private

  def _poll_options(options)
    raise ArgumentError, "options must be a Hash" unless options.is_a?(Hash)

    timeout = _poll_seconds(options, :timeout)
    interval = _poll_seconds(options, :interval)
    max_interval = _poll_seconds(options, :max_interval)
    timing = timeout || interval || max_interval
    # Only legacy polling inherits the hash default for missing :tries.
    tries = timing ? options.fetch(:tries, nil) : (options[:tries] || DEFAULT_RELOAD_TRIES)
    if !tries.nil? && !(tries.is_a?(Integer) && tries >= 0)
      raise ArgumentError, "tries must be a non-negative integer"
    end
    return [tries, nil, 1, 1] unless timing

    tries = DEFAULT_RELOAD_TRIES if tries.nil? && timeout.nil?
    interval ||= [1, max_interval].compact.min
    max_interval ||= [8, interval].max
    raise ArgumentError, "max_interval must be at least interval" if max_interval < interval

    [tries, timeout, interval, max_interval]
  end

  def _poll_seconds(options, key)
    seconds = options.fetch(key, nil)
    return if seconds.nil?

    unless seconds.is_a?(Numeric) && seconds.real? && seconds.finite?
      raise ArgumentError, "#{key} must be a finite number"
    end
    if key == :timeout
      raise ArgumentError, "timeout must be non-negative" if seconds.negative?
    elsif !seconds.positive?
      raise ArgumentError, "#{key} must be positive"
    end

    seconds
  end

  def _poll_budget(timeout)
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    lambda do |delay = 0|
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
      remaining = timeout - elapsed
      raise Transloadit::Exception::ReloadTimeout.new(self, timeout) if remaining <= delay

      remaining
    end
  end

  def _reload_with_budget!(budget)
    budget.call
    replace PollRequest.new(_validated_status_url, request_options: transloadit&.request_options, &budget).get
  rescue Transloadit::Exception::RequestFailed => error
    # Faraday may wrap an open timeout in ConnectionFailed.
    cause = error.cause
    original = cause&.cause
    if cause.is_a?(Faraday::TimeoutError) || original.is_a?(Timeout::Error) || original.is_a?(Errno::ETIMEDOUT)
      budget.call
    end
    raise
  end

  class PollRequest < Transloadit::Request
    def initialize(url, request_options: nil, &budget)
      super(url, request_options: request_options)
      @budget = budget
    end

    protected

    def connection_for(base_url)
      super.tap { |connection| connection.use Deadline, budget: @budget }
    end

    # Faraday builds the adapter lazily. Measure again immediately before dispatch.
    class Deadline < Faraday::Middleware
      def on_request(env)
        remaining = options.fetch(:budget).call
        request = env.request
        %i[open_timeout read_timeout write_timeout].each do |phase|
          current = request[phase] || request.timeout || net_http_default(phase)
          request[phase] = [current, remaining].compact.min
        end
        request.timeout = [request.timeout, remaining].compact.min
      end

      private

      def net_http_default(phase)
        return unless defined?(Faraday::Adapter::NetHttp) && app.is_a?(Faraday::Adapter::NetHttp)

        defaults = Net::HTTP.default_configuration if Net::HTTP.respond_to?(:default_configuration)
        (defaults || {}).fetch(phase, 60)
      end
    end
  end
  private_constant :PollRequest

  def _validated_status_url
    url = assembly_ssl_url
    unless url.is_a?(String) && !url.empty?
      raise ArgumentError, "Assembly response does not include a status URL"
    end

    Transloadit::Request.validate_absolute_url(url)
  end
end
