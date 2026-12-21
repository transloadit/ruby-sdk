require "transloadit"

module Transloadit::Exception
  #
  # Exception raised when an HTTP request cannot be completed.
  # The original transport error is available through +cause+.
  #
  class RequestFailed < StandardError
  end

  # Exception raised when an operation requires a configured Auth Secret.
  class MissingSecret < StandardError
    def initialize(message = "An Auth Secret is required to verify notifications")
      super
    end
  end

  # Exception raised when an Assembly notification cannot be authenticated.
  class InvalidSignature < StandardError
    def initialize
      super("Invalid notification signature")
    end
  end

  # Exception raised when authenticated JSON lacks an Assembly status code.
  class InvalidNotification < StandardError
  end

  #
  # Exception raised when Rate limit error response is returned from the API.
  # See {Rate Limiting}[https://transloadit.com/docs/api-docs/#rate-limiting]
  #
  class RateLimitReached < StandardError
    # @return [Transloadit::Response] the API response that reported the rate limit
    attr_reader :response

    def initialize(response)
      @response = response
      super("Transloadit Rate Limit Reached. Retry in #{response.wait_time} seconds")
    end
  end

  #
  # Exception raised when Response#reload_until_finished! reaches limit specified in :tries option
  #
  class ReloadLimitReached < StandardError
    def message
      "reload_until_finished! reached limit specified in :tries option. This is not a rate limit and you may continue to poll for updates."
    end
  end

  #
  # Exception raised when Response#reload_until_finished! exceeds the :timeout deadline.
  #
  class ReloadTimeout < StandardError
    # @return [Transloadit::Response, nil] the most recent Assembly response
    attr_reader :response

    # @return [Numeric, nil] the configured timeout in seconds
    attr_reader :timeout

    def initialize(message = nil, response: nil, timeout: nil)
      @response = response
      @timeout = timeout
      super(message || default_message)
    end

    private

    def default_message
      if timeout
        "reload_until_finished! exceeded timeout of #{timeout} seconds. This is not a rate limit and you may continue to poll for updates."
      else
        "reload_until_finished! exceeded timeout. This is not a rate limit and you may continue to poll for updates."
      end
    end
  end

  # Raised for invalid JSON or when polling finds no usable Assembly status.
  # It remains a MultiJson::ParseError so existing rescue clauses keep working;
  # +data+ and +raw_body+ both return the original body.
  class InvalidResponse < MultiJson::ParseError
    # @return [Integer] the HTTP status of the invalid response
    attr_reader :status

    # @return [String] the original body, which may contain sensitive diagnostics
    attr_reader :raw_body

    def initialize(status:, raw_body:)
      # Only the message is passed on: MultiJson versions differ in their other arguments.
      super("Transloadit returned invalid JSON (HTTP #{status})")
      @status = status
      @raw_body = raw_body
      @data = raw_body
    end
  end
end
