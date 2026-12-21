require "transloadit"
require "securerandom"

module Transloadit::Response::Assembly
  # @return [Transloadit, nil] the client used to authenticate Assembly actions
  attr_accessor :transloadit

  def reload!
    replace Transloadit::Request.new(_validated_status_url).get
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
    tries = options[:tries] || DEFAULT_RELOAD_TRIES

    tries.times do
      sleep(status_rate_limit? ? [1, wait_time].max : 1)
      reload!
      return self if finished?
    end

    raise Transloadit::Exception::ReloadLimitReached
  end

  private

  def _validated_status_url
    url = assembly_ssl_url
    unless url.is_a?(String) && !url.empty?
      raise ArgumentError, "Assembly response does not include a status URL"
    end

    Transloadit::Request.validate_absolute_url(url)
  end
end
