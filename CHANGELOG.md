### Unreleased

### 5.1.0 / 2026-12-31

- Add `request_options` to `Transloadit.new` to set `open_timeout`, `read_timeout`, `write_timeout`, or `timeout` for every request of that client. Defaults are unchanged (see README section 13).
- Two different requests with the same parameters within one second no longer fail.
- Signed Smart CDN URLs now work for file names with spaces and parentheses.
- Signed Smart CDN URLs contain one `sig` parameter.

### 5.0.1 / 2026-12-28

- IDs are now escaped in request addresses. An empty ID, `.` and `..` raise an `ArgumentError`. Pass IDs unescaped: an ID that you escaped yourself is now escaped twice.

### 5.0.0 / 2026-12-21

- BREAKING: Require HTTPS and a configured trusted host for absolute API URLs in `Transloadit::Request` and Assembly `reload!`/`cancel!` status URLs, defaulting `Transloadit::Request.trusted_hosts` to `["*.transloadit.com"]` while preserving relative API paths. Plain `http://`, lookalike suffixes, embedded userinfo, unconfigured ports, and malformed/hostless Assembly status URLs now raise `ArgumentError` before any network request. `Request#url` is now deep-frozen (including for relative paths), so mutating it in place raises `FrozenError`; construct a new `Transloadit::Request` with the updated URL instead. Custom HTTPS endpoints and development domains (`*.transloadit.dev`, `*.transloadit.work`) are opt-in via `Transloadit::Request.trusted_hosts=` (required for Assembly `reload!`/`cancel!`) or per-request `trusted_hosts:` on `Transloadit::Request.new` (see README section 12).
- `reload_until_finished!` now returns immediately for finished Assemblies, including errors. By default or with `tries` alone, it still waits one second before each poll unless the server asks for longer.
- Check wrappers that forward `timeout`, `interval`, or `max_interval` to `reload_until_finished!`. Earlier versions ignored these options. Omit them or pass `nil` to keep one-second polling. A valid timing value enables bounded backoff.
- Supply a Hash of options and use non-negative integers for `tries`. Timing values must be finite numbers in seconds. A timeout can be zero. Intervals must be positive, and an explicit `max_interval` must be at least the explicit `interval`. Values such as `timeout: false`, `timeout: "10"`, and `interval: 0` now raise `ArgumentError`.
- `tries` defaults to 600 without `timeout`. With `timeout`, only an explicit `tries` limits attempts. Whichever limit comes first raises `ReloadLimitReached` (attempts) or `ReloadTimeout` (time).
- The polling budget covers parsing, waits, and requests. At dispatch, the remaining time caps open, read, and write timeouts separately. A poll can finish after the deadline and still return a terminal result.
- Assembly status rate limits (`status_rate_limit?`) no longer mark an Assembly as finished. Polling honors `info.retryIn` or a numeric `Retry-After` header. Both `reload!` and `cancel!` retain the original status URL.
- `cancel!` authenticates with the client from `create!`, `get`, or `replay` and signs the request when the client has an Auth Secret. Cancellation without a client remains unsigned.
- Cache parsed JSON until the response is reloaded or replaced. Empty or invalid JSON raises `Transloadit::Exception::InvalidResponse`, a `MultiJson::ParseError` with `status`, `raw_body`, and the parser error as `cause` when available.

### 4.2.2 / 2026-12-17

- Fix response and notification decoding with JSON 3 on Ruby 3.1. Applications no longer need to pin JSON below 3 for the SDK.

### 4.2.1 / 2026-12-09

- Republish the 4.2.0 changes: the 4.2.0 gem on RubyGems was built without any files and cannot be required. The gemspec now refuses to build when `git ls-files` returns nothing.

### 4.2.0 / 2026-12-09

- Add `Transloadit#signed_assembly_params` to sign Assembly instructions on the server for browser uploads with Uppy.
- Add `Transloadit#verify_notification!` to verify Assembly webhooks using the legacy SHA-1 form signature or the SHA-256 or SHA-384 `Transloadit-Signature` header.
  It raises distinct exceptions under `Transloadit::Exception` for a missing Auth Secret (`MissingSecret`), failed authentication (`InvalidSignature`), or authenticated JSON without an Assembly status code (`InvalidNotification`).

### 4.1.0 / 2026-10-18

- Add `uploads: {name => io}` to Assembly options and `create!` for named multipart uploads, separate from signed JSON Instructions.
- Send custom `fields` only in signed JSON, preserving numbers, booleans, arrays, objects, and null without duplicate form fields.
- Keep IOs in legacy `fields` working as named uploads throughout v4, omit them from JSON, and warn to migrate to `uploads` before the next major release. Positional `file_N` uploads and `create!(fields: metadata)` overrides remain supported.
- Restore in-memory uploads to their original position on rate-limit retries and raise a clear `IOError` when a non-seekable upload cannot be retried.

### 4.0.0 / 2026-09-03

- BREAKING: Replace the long-dormant `rest-client` transport with Faraday 2 and `faraday-multipart`.
- BREAKING: Raise the minimum supported Ruby version from 3.0 to 3.1.
- Keep HTTP client types out of SDK responses and exceptions while preserving response status, headers, body access, multipart ordering, and rate-limit retries.
- Add a [v3 to v4 migration guide](MIGRATING_TO_V4.md).
- Test all Ruby versions from the supported minimum through Ruby 4.0.

### 3.1.2 / 2025-10-29

- Compress e2e fixture asset to keep gem size close to previous releases (kvz)
- Ensure binary assets (images/audio) are marked via `.gitattributes` to avoid line ending mangling (kvz)
- Document GitHub release helper and add RubyGems publish script (kvz)

### 3.1.1 / 2025-10-28

- Add optional live end-to-end upload harness and CI job for parity verification, defaulted in Docker tests (kvz)
- Restore missing `require "uri"` to prevent `NameError` when loading `Transloadit::Request` (kvz)

### 3.1.0 / 2024-11-24

- Add Smart CDN signature support via `signed_smart_cdn_url` method (kvz)

### 3.0.2 / 2024-03-01

- Upgrade signature algorithm to more secure SHA-384 [#69](https://github.com/transloadit/ruby-sdk/pull/69) (@aduh95)

### 3.0.1 / 2024-01-10

- Fix `undefined method` errors when handling network exceptions [#67](https://github.com/transloadit/ruby-sdk/pull/67) (@Acconut)

### 3.0.0 / 2024-01-10

- BREAKING: Drop support for EOL'd Ruby 2.x
- Ensure that signature is sent before files [#65](https://github.com/transloadit/ruby-sdk/pull/65) (@Acconut)
- Send requests via HTTPS by default [#64](https://github.com/transloadit/ruby-sdk/pull/64) (@Acconut)
- Prevent duplicate assembly steps [#49](https://github.com/transloadit/ruby-sdk/issues/27) (@ifedapoolarewaju)
- Send "Transloadit-Client" header for every request (@ifedapoolarewaju)
- Send all requests via HTTPS by default
- Position signature before any files in requests [#51](https://github.com/transloadit/ruby-sdk/issues/51)

### 2.0.1 / 2017-01-23

- Use the ssl enabled url as the API base url (@ifedapoolarewaju)

### 2.0.0 / 2016-12-03

- Drop support for EOL'd Ruby 1.9.x and Ruby 2.0, please use version 1.2.0 if you need support for older
  Ruby versions.
- Fix compatibility to Ruby >=2.1 and Rails 5.
- Remove bored instance logic (thanks @ifedapoolarewaju for the PR). This shouldn't affect users at all and removes
  the need for another HTTP request before the actual HTTP request.
- We now have the `transloadit.bill` method to retrieve billing reports. (@ifedapoolarewaju)
- Deprecate `assembly.submit!` method for `assembly.create!`. This shouldn't affect users as the `submit!` method remains
  as an alias for `create!`. (@ifedapoolarewaju)
- Add support for new `assembly` methods (Thanks @ifedapoolarewaju):
  - list to get a list of all assemblies.
  - get to retrieve a particular assembly. Requires assembly id to be passed as argument.
  - replay to replay a particular assembly. Requires assembly id to be passed as argument.
  - get_notifications to get a list of all assembly notifications.
  - replay_notification to replay the notification of a particular assembly. Requires assembly id to be passed as argument.
- We now have a Template api with the following methods:
  - create to create a new template.
  - list to get a list of all templates.
  - get to retrieve a particular template.
  - update to update a particular template.
  - delete to delete a particular template.
- Add rate limit feature to implicitly retry assembly creation when the rate limit is reached.
- Add `assembly.reload_until_finished!` which calls `reload!` once per second until assembly is finished (@gbuesing)
- Added example files with a [small tutorial](examples/README.md) in `examples` (@jasonaibrahim)

### 1.2.0 / 2015-12-28

- allow custom fields to be passed to Transloadit and received back in the response (thanks @Acconut for the pull request)

### 1.1.4 / 2015-12-14

- fix Ruby 1.9.x compatibility by explicitly requiring mime-types 2.99

### 1.1.3 / 2014-08-21

- Use rest-client < 1.7.0 for Ruby version below 1.9 to stay 1.8 compatible.

### 1.1.2 / 2014-06-17

- Fix deprecation warning on Ruby 2.1.0 for OpenSSL::Digest (thanks @pekeler for the patch)

### 1.1.1 / 2013-06-25

- request.get with secret (thanks @miry for the patch)

### 1.1.0 / 2013-04-22

- We now have more statuses available in the response:
  - finished? to check if processing is finished
  - error? to check if processing failed with errors
  - canceled? to check if processing was canceled
  - aborted? to check if processing was aborted
  - executing? to check if processing is still executing
  - uploading? to check if the upload is still going
- Please use `finished?` to check if procssing is finished and `completed?` to
  check if completed successfully

### 1.0.5 / 2013-03-13

- Use MultiJSON so everyone can use the JSON parser they like. (thanks @kselden for the patch)
- Switch to Kramdown for RDoc formatting
- Support jRuby 1.8/1.9 and MRI 2.0.0 too

### 1.0.4 / 2013-03-06

- allow symbols as keys for response attributes (thanks @gbuesing for reporting)

### 1.0.3 / 2012-11-10

- Support max_size option

### 1.0.1 / 2011-02-08

[Full list of changes](https://github.com/transloadit/ruby-sdk/compare/v1.0.0...v1.0.1)

- Enhancements

  - support custom form fields for Transloadit::Assembly

- New Maintainers
  - Robin Mehner <robin@coding-robin.de>

### 1.0.0 / 2011-09-06

- Initial release
