# Compares the requests this SDK really sends with Transloadit's public OpenAPI document.
#
#   bundle exec ruby scripts/api_coverage.rb            # check against the baseline
#   bundle exec ruby scripts/api_coverage.rb --update   # rewrite the baseline
#
# Reads the document from TRANSLOADIT_OPENAPI, or else downloads the public copy. Nothing
# else touches the network: WebMock answers every SDK request.

$:.unshift File.expand_path("../lib", __dir__)

require "json"
require "net/http"
require "stringio"
require "timeout"
require "transloadit"
require "webmock"

module ApiCoverage
  OPENAPI_URL = "https://api2.transloadit.com/openapi.json"
  BASELINE = File.expand_path("api_coverage_baseline.txt", __dir__)
  UPDATE_COMMAND = "bundle exec ruby scripts/api_coverage.rb --update"
  HTTP_METHODS = %w[get put post delete options head patch trace].freeze
  STATUS_URL = "https://api2-sample.transloadit.com/assemblies/sample-id"

  CLIENT = Transloadit.new(key: "sample-key", secret: "sample-secret")
  STEP = CLIENT.step("resized", "/image/resize", width: 10)

  def self.assembly
    CLIENT.assembly(steps: STEP)
  end

  # An Assembly status as returned by create!, get and replay.
  def self.status
    body = JSON.generate(ok: "ASSEMBLY_EXECUTING", assembly_ssl_url: STATUS_URL)
    response = Transloadit::Response.new(body: body, headers: {}, status: 200)
    response.extend!(Transloadit::Response::Assembly).tap { |status| status.transloadit = CLIENT }
  end

  # One sample call for every public method that sends a request to an endpoint the SDK chooses.
  CALLS = {
    "Transloadit#bill" => -> { CLIENT.bill(1, 2026) },
    "Transloadit::Assembly#create!" => -> { assembly.create!(StringIO.new("sample")) },
    "Transloadit::Assembly#get" => -> { assembly.get("sample-id") },
    "Transloadit::Assembly#get_notifications" => -> { assembly.get_notifications },
    "Transloadit::Assembly#list" => -> { assembly.list },
    "Transloadit::Assembly#replay" => -> { assembly.replay("sample-id") },
    "Transloadit::Assembly#replay_notification" => -> { assembly.replay_notification("sample-id") },
    "Transloadit::Assembly#submit!" => -> { assembly.submit!(StringIO.new("sample")) },
    "Transloadit::Response::Assembly#cancel!" => -> { status.cancel! },
    "Transloadit::Response::Assembly#reload!" => -> { status.reload! },
    "Transloadit::Response::Assembly#reload_until_finished!" => -> { status.reload_until_finished!(interval: 0.001) },
    "Transloadit::Template#create" => -> { CLIENT.template.create(name: "sample", template: {steps: {}}) },
    "Transloadit::Template#delete" => -> { CLIENT.template.delete("sample-id") },
    "Transloadit::Template#get" => -> { CLIENT.template.get("sample-id") },
    "Transloadit::Template#list" => -> { CLIENT.template.list },
    "Transloadit::Template#update" => -> { CLIENT.template.update("sample-id", name: "sample") }
  }.freeze

  # Public methods without a sample call, grouped by the reason.
  NO_REQUEST = {
    "reads or writes a local attribute" => %w[
      Transloadit#duration Transloadit#duration= Transloadit#key Transloadit#key= Transloadit#max_size
      Transloadit#max_size= Transloadit#request_options Transloadit#secret Transloadit#secret= Transloadit::ApiModel#options
      Transloadit::ApiModel#options= Transloadit::ApiModel#transloadit
      Transloadit::Exception::InvalidResponse#raw_body Transloadit::Exception::InvalidResponse#status
      Transloadit::Exception::RateLimitReached#response Transloadit::Exception::ReloadTimeout#response
      Transloadit::Exception::ReloadTimeout#timeout Transloadit::Request#secret Transloadit::Request#secret=
      Transloadit::Request#url Transloadit::Response#code Transloadit::Response#headers
      Transloadit::Response#status Transloadit::Response::Assembly#transloadit
      Transloadit::Response::Assembly#transloadit= Transloadit::Step#name Transloadit::Step#name=
      Transloadit::Step#options Transloadit::Step#options= Transloadit::Step#robot
    ],
    "builds or formats a local object" => %w[
      Transloadit#assembly Transloadit#inspect Transloadit#step Transloadit#template Transloadit#to_hash
      Transloadit#to_json Transloadit::ApiModel#inspect Transloadit::ApiModel#to_hash
      Transloadit::ApiModel#to_json Transloadit::Assembly#steps Transloadit::Assembly#to_hash
      Transloadit::Exception::ReloadLimitReached#message Transloadit::Request#inspect
      Transloadit::Response#inspect Transloadit::Step#inspect Transloadit::Step#to_hash
      Transloadit::Request._normalize_request_options Transloadit::Step#to_json Transloadit::Step#use
    ],
    "signs or verifies data locally" => %w[
      Transloadit#signed_assembly_params Transloadit#signed_smart_cdn_url Transloadit#verify_notification!
      Transloadit::Request._hmac
    ],
    "configures or applies local URL validation" => %w[
      Transloadit::Request.reset_trusted_hosts! Transloadit::Request.trusted_host?
      Transloadit::Request.trusted_hosts Transloadit::Request.trusted_hosts=
      Transloadit::Request.validate_absolute_url Transloadit::Request.validate_url
    ],
    "reads or replaces a response that was already received" => %w[
      Transloadit::JsonParser.load Transloadit::Response#[] Transloadit::Response#body
      Transloadit::Response#extend! Transloadit::Response#replace Transloadit::Response::Assembly#aborted?
      Transloadit::Response::Assembly#assembly_ssl_url Transloadit::Response::Assembly#canceled?
      Transloadit::Response::Assembly#completed? Transloadit::Response::Assembly#error?
      Transloadit::Response::Assembly#executing? Transloadit::Response::Assembly#finished?
      Transloadit::Response::Assembly#rate_limit? Transloadit::Response::Assembly#replace
      Transloadit::Response::Assembly#replaying? Transloadit::Response::Assembly#status_rate_limit?
      Transloadit::Response::Assembly#uploading? Transloadit::Response::Assembly#wait_time
    ],
    "low-level transport: the caller chooses the path, so it supports no endpoint by itself" => %w[
      Transloadit::Request#delete Transloadit::Request#get Transloadit::Request#post Transloadit::Request#put
    ]
  }.freeze

  # Autoloads that cannot be resolved. Any other LoadError stops the check.
  BROKEN_AUTOLOADS = %w[Transloadit::SmartCDN].freeze

  module_function

  def namespaces(mod = Transloadit, seen = [])
    return seen if seen.include?(mod)

    seen << mod
    mod.constants(false).each do |name|
      value = mod.const_get(name)
      namespaces(value, seen) if value.is_a?(Module) && value.name.to_s.start_with?("Transloadit")
    rescue LoadError
      raise unless BROKEN_AUTOLOADS.include?("#{mod}::#{name}")
    end
    seen
  end

  # Methods are listed under the module that defines them. Those from Ruby or from other gems are left out.
  def public_methods_of(mod)
    instance = mod.public_instance_methods.filter_map do |name|
      owner = mod.instance_method(name).owner
      "#{owner}##{name}" if owner.name.nil? || owner.name.start_with?("Transloadit")
    end
    singleton = mod.singleton_methods.filter_map do |name|
      next unless mod.singleton_class.public_method_defined?(name)

      owner = mod.method(name).owner
      "#{mod}.#{name}" if owner == mod.singleton_class || owner.to_s.start_with?("Transloadit")
    end
    instance + singleton
  end

  def method_problems
    methods = namespaces.flat_map { |mod| public_methods_of(mod) }.uniq
    exempt = NO_REQUEST.values.flatten
    listed = CALLS.keys + exempt
    (methods - listed).sort.map { |name| "#{name} is public: add a sample call to CALLS or a reason to NO_REQUEST" } +
      (listed - methods).sort.map { |name| "#{name} is not a public method: remove it from CALLS or NO_REQUEST" } +
      listed.tally.select { |_, count| count > 1 }.keys.map { |name| "#{name} is listed more than once" }
  end

  def load_document
    path = ENV["TRANSLOADIT_OPENAPI"].to_s
    return JSON.parse(File.read(path, encoding: "UTF-8")) unless path.empty?

    response = Timeout.timeout(30) { Net::HTTP.get_response(URI(OPENAPI_URL)) }
    abort "Could not download #{OPENAPI_URL}: HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)
    JSON.parse(response.body)
  end

  def check_paths(paths)
    paths.each do |path, item|
      abort "Unsupported $ref as the path item of #{path}" if item.key?("$ref")
      mixed = path.split("/").find { |part| part.include?("{") && !part.match?(/\A\{[^{}]+\}\z/) }
      abort "Unsupported mix of text and parameter in #{path}: #{mixed}" if mixed
    end
  end

  # Returns {sample method name => ["GET /path", ...]} as seen by the fake transport.
  def record_requests
    requests = []
    WebMock.enable!
    WebMock.disable_net_connect!
    WebMock.stub_request(:any, /.*/).to_return do |request|
      uri = request.uri
      host = uri.host unless uri.host.match?(/\Aapi2(-[a-z0-9-]+)?\.transloadit\.com\z/)
      requests << "#{request.method.upcase} #{host}#{uri.path}"
      {status: 200, body: JSON.generate(ok: "ASSEMBLY_COMPLETED", assembly_ssl_url: STATUS_URL)}
    end

    verbose, $VERBOSE = $VERBOSE, nil # submit! warns that it is deprecated
    CALLS.to_h do |name, call|
      requests.clear
      Timeout.timeout(10) { call.call }
      abort "The sample call for #{name} sent no request" if requests.empty?
      [name, requests.uniq]
    rescue Timeout::Error
      abort "The sample call for #{name} did not finish within 10 seconds"
    end
  ensure
    $VERBOSE = verbose
    WebMock.disable!
  end

  # As in OpenAPI, the path is resolved before the method, and a literal segment wins over a parameter.
  def find_operation(paths, request)
    method, path = request.split(" ", 2)
    template = paths.keys.sort_by { |key| key.split("/").map { |part| part.start_with?("{") ? 1 : 0 } }.find do |key|
      /\A#{key.split(/\{[^}]+\}/, -1).map { |literal| Regexp.escape(literal) }.join("[^/]+")}\z/.match?(path)
    end
    paths.dig(template, method.downcase, "operationId") if template
  end

  def run(update:)
    paths = load_document.fetch("paths")
    check_paths(paths)
    problems = method_problems
    abort "Unrecorded or outdated methods:\n  #{problems.join("\n  ")}" unless problems.empty?

    reached = Hash.new { |hash, id| hash[id] = [] }
    outside = []
    record_requests.each do |name, requests|
      requests.each do |request|
        id = find_operation(paths, request)
        id ? reached[id] << name : outside << "#{request} (#{name})"
      end
    end

    operations = paths.flat_map { |path, item| item.slice(*HTTP_METHODS).values.map { |op| [op.fetch("operationId"), path] } }
    resumable, api = operations.partition { |_, path| path.match?(%r{\A/resumable/files(/|\z)}) }.map { |pairs| pairs.map(&:first) }
    supported, missing = api.partition { |id| reached.key?(id) }
    # The SDK uses no tus library, so resumable operations are listed apart and never count as missing.
    sections = {
      "missing" => missing,
      "outside" => outside,
      "resumable" => resumable.map { |id| "#{id}: #{reached.key?(id) ? reached[id].sort.join(", ") : "not sent"}" },
      "supported" => supported.map { |id| "#{id}: #{reached[id].sort.join(", ")}" }
    }
    actual = sections.flat_map { |section, lines| lines.sort.map { |line| "#{section} #{line}" } }
    puts actual, "", sections.map { |section, lines| "#{section}: #{lines.size}" }.join(", ")

    if update
      File.write(BASELINE, actual.map { |line| "#{line}\n" }.join)
      return puts "Updated #{BASELINE}"
    end

    baseline = File.exist?(BASELINE) ? File.readlines(BASELINE, chomp: true, encoding: "UTF-8") : []
    return puts "API coverage matches the baseline." if actual == baseline

    changes = (actual - baseline).map { |line| "add:    #{line}" } + (baseline - actual).map { |line| "remove: #{line}" }
    changes << "sort the lines and remove duplicates" if changes.empty?
    abort "API coverage differs from #{BASELINE}:\n  #{changes.join("\n  ")}\nTo accept this, run: #{UPDATE_COMMAND}"
  end
end

ApiCoverage.run(update: ARGV.include?("--update"))
