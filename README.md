[![Build Status](https://github.com/transloadit/ruby-sdk/actions/workflows/ci.yml/badge.svg)](https://github.com/transloadit/ruby-sdk/actions/workflows/ci.yml)
[![Coverage](https://codecov.io/gh/transloadit/ruby-sdk/branch/main/graph/badge.svg)](https://codecov.io/gh/transloadit/ruby-sdk)

# Transloadit Ruby SDK

A **Ruby** Integration for [Transloadit](https://transloadit.com)'s file uploading and encoding service

## Intro

[Transloadit](https://transloadit.com) is a service that helps you handle file uploads, resize, crop and watermark your images, make GIFs, transcode your videos, extract thumbnails, generate audio waveforms, and so much more. In short, [Transloadit](https://transloadit.com) is the Swiss Army Knife for your files.

This is a **Ruby** SDK to make it easy to talk to the [Transloadit](https://transloadit.com) REST API.

_If you run Ruby on Rails and are looking to integrate with the browser for file uploads, checkout the [rails-sdk](https://github.com/transloadit/rails-sdk)._

## Install

```bash
gem install transloadit
```

Upgrading from v3? See the [v4 migration guide](MIGRATING_TO_V4.md) for response, exception, and
file-handle compatibility notes.

## Usage

To get started, you need to require the 'transloadit' gem:

```bash
$ irb -rubygems
>> require 'transloadit'
=> true
```

Then create a Transloadit instance, which will maintain your
[authentication credentials](https://transloadit.com/accounts/credentials)
and allow us to make requests to [the API](https://transloadit.com/docs/api/).

```ruby
transloadit = Transloadit.new(
  :key    => 'MY_TRANSLOADIT_KEY',
  :secret => 'MY_TRANSLOADIT_SECRET'
)
```

### Sign browser uploads with Uppy

On your authenticated server endpoint, sign the Assembly instructions you
choose for the upload. Return the resulting hash as the JSON response.

```ruby
options = transloadit.signed_assembly_params(
  template_id: 'MY_TEMPLATE_ID',
  notify_url: 'https://example.com/transloadit/notifications',
  fields: { upload_id: 'MY_UPLOAD_ID' }
)

options.to_json
```

In the browser, return that response from Uppy's
[`assemblyOptions`](https://uppy.io/docs/transloadit/#assemblyoptions) callback.
The response contains `params`, the JSON string with your Assembly instructions
and signed `fields`, and `signature`, its prefixed HMAC. Keep `params` as a string
so Uppy sends the same bytes the server signed. Keep the Auth Secret on the
server and give files to the uploader.

Use `steps:` to supply inline instructions that can be shared with the browser.
Keep credentials in a saved Template or reference stored Template Credentials
from your steps. The helper generates a fresh `nonce` and sets `auth.expires`
using the client's `duration` (five minutes by default). You can set an explicit
expiry with `expires: '2030-01-02T03:04:05Z'` and supply your own unique `nonce:`.
Request signatures default to `sha384:`.
Set `algorithm:` to select `sha1`, `sha256`, `sha384`, or `sha512` according to
your [Auth Key settings](https://transloadit.com/docs/api/authentication/).

### 1. Resize and store an image

This example demonstrates how you can create an <dfn>Assembly</dfn> to resize an image
and store the result on [Amazon S3](https://aws.amazon.com/s3/).

```ruby
require 'transloadit'

transloadit = Transloadit.new(
  :key    => 'MY_TRANSLOADIT_KEY',
  :secret => 'MY_TRANSLOADIT_SECRET'
)

# First, we create two steps: one to resize the image to 320x240, and another to
# store the image in our S3 bucket.
resize = transloadit.step 'resize', '/image/resize',
  :width  => 320,
  :height => 240

store  = transloadit.step 'store', '/s3/store',
  :key    => 'MY_AWS_KEY',
  :secret => 'MY_AWS_SECRET',
  :bucket => 'MY_S3_BUCKET'

# Now that we have the steps, we create an assembly (which is just a request to
# process a file or set of files) and let Transloadit do the rest.
assembly = transloadit.assembly(
  :steps => [ resize, store ]
)

response = assembly.create! open('/PATH/TO/FILE.jpg')

# reloads the response once per second until all processing is finished
response.reload_until_finished!

if response.error?
  # handle error
else
  # handle other cases
  puts response
end
```

<div class="alert alert-note">
  <strong>Note:</strong> The <dfn>Assembly</dfn> method <code>submit!</code> has been deprecated and replaced with <code>create!</code>.
  The <code>submit!</code> method remains as an alias of <code>create!</code> for backward Compatibility.
</div>

When the `create!` method returns, the file has been uploaded but may not yet
be done processing. We can use the returned object to check if processing has
completed, or examine other attributes of the request.

```ruby
# returns the unique API ID of the assembly
response[:assembly_id] # => '9bd733a...'

# returns the API URL endpoint for the assembly
response[:assembly_ssl_url] # => 'https://api2.vivian.transloadit.com/assemblies/9bd733a...'

# checks how many bytes were expected / received by transloadit
response[:bytes_expected] # => 92933
response[:bytes_received] # => 92933

# checks if all processing has been finished
response.finished? # => false

# cancels further processing on the assembly
response.cancel! # => true

# checks if processing was successfully completed
response.completed? # => true

# checks if the processing returned with an error
response.error? # => false
```

Assembly responses returned by `create!`, `get`, and `replay` retain their client
for cancellation. `cancel!` includes authentication and signs the DELETE request
when that client has an Auth Secret, so it works with Workspaces that require
correct signatures. Responses constructed directly without a client retain
the existing unsigned cancellation behavior.

It's important to note that none of these queries are "live" (with the
exception of the `cancel!` method). They all check the response given by the
API at the time the <dfn>Assembly</dfn> was created. You have to explicitly ask the
<dfn>Assembly</dfn> to reload its results from the API.

```ruby
# reloads the response's contents from the REST API
response.reload!

# wait one second between polls, up to 300 attempts
response.reload_until_finished!(tries: 300)

# alternatively, use a 90-second polling budget with backoff
response.reload_until_finished!(timeout: 90, interval: 0.5, max_interval: 4)
```

`reload_until_finished!` returns the same response immediately if the Assembly
has finished, including when it ended in an error. By default, or with only
`tries`, it waits one second before each poll.

Check any wrappers that forward options. Earlier versions ignored `timeout`,
`interval`, and `max_interval`. Non-`nil` values now enable backoff. The first wait
is `interval` seconds (default 1). Each subsequent wait grows by 1.5×, or 2×
after a status rate limit, up to `max_interval` (default 8 seconds). A longer
server delay always takes precedence. Use `max_interval: 1` with a timeout to
keep one-second polling. Both intervals must be positive. If you set both,
`max_interval` must be at least `interval`. If you set just one, the other
default adjusts as needed to keep the first wait within the maximum.

Without `timeout`, `tries` defaults to 600. With `timeout`, only an explicit
`tries` limits attempts. The first limit reached wins. Exhausting attempts raises
`Transloadit::Exception::ReloadLimitReached`. If time runs out or the next wait
would use all remaining time, `Transloadit::Exception::ReloadTimeout` exposes
the latest `response` and the configured `timeout` in seconds.

The monotonic budget includes parsing, waits, and requests. At dispatch, each
polling GET caps the open, read, and write timeouts at the remaining budget.
Net::HTTP applies these limits separately, so a request in progress can finish
after the deadline. A terminal result still counts and no further poll starts.

Assembly status rate limits are temporary polling errors. `reload_until_finished!`
keeps polling the original status URL and waits at least the server’s `info.retryIn`
seconds (or a numeric `Retry-After` header) before retrying. `cancel!` also keeps
using the original status URL. The `tries` limit still applies. A status rate limit does
not make `finished?` return `true`; `status_rate_limit?` identifies this response.

In general, you use hash accessor syntax to query any direct attribute from
the [response](https://transloadit.com/docs/api/#assembly-status-response).
Methods suffixed by a question mark provide a more readable way of querying
state (e.g., `assembly.completed?` vs. checking the result of
`assembly[:ok]`). Methods suffixed by a bang make a live query against the
Transloadit HTTP API.

Responses parse their JSON body once and discard that cached value when reloaded
or replaced. If the API or an upstream proxy returns invalid or empty JSON,
accessing `body` or a response attribute raises
`Transloadit::Exception::InvalidResponse`, a subclass of `MultiJson::ParseError`.
The exception exposes `status`, `raw_body`, and the original parser error through
`cause` when available. Its message includes the HTTP status without including the
response body. Treat the raw diagnostics as potentially sensitive when handling
the exception.

### 2. Uploading multiple files

Multiple files can be given to the `create!` method in order to upload more
than one file in the same request. You can also pass a single <dfn>Step</dfn> for the
`steps` parameter, without having to wrap it in an Array.

```ruby
require 'transloadit'

transloadit = Transloadit.new(
  :key    => 'MY_TRANSLOADIT_KEY',
  :secret => 'MY_TRANSLOADIT_SECRET'
)

assembly = transloadit.assembly(steps: store)

response = assembly.create!(
  open('puppies.jpg'),
  open('kittens.jpg'),
  open('ferrets.jpg')
)
```

You can also pass an array of files to the `create!` method.
Just unpack the array using the splat `*` operator.

```ruby
files = [open('puppies.jpg'), open('kittens.jpg'), open('ferrets.jpg')]
response = assembly.create! *files
```

For names that match a Step's `use.fields` selector, pass `uploads: {name => io}`
to `assembly` or `create!`. Uploads are multipart parts and are excluded from
the signed JSON Instructions. Open files in binary mode and close them after
the request; the SDK leaves caller-owned files open.

```ruby
File.open('puppies.jpg', 'rb') do |photo|
  response = transloadit.assembly(
    steps: {
      resize: {
        robot: '/image/resize',
        use: {fields: ['photo']},
        width: 320,
        height: 240
      }
    },
    uploads: {photo: photo},
    fields: {count: 2, enabled: false, details: {caption: 'Puppies'}}
  ).create!
end
```

Alternatively, use `assembly.create!(uploads: {photo: photo}, fields: metadata)`.
Per-call `uploads` and `fields` each replace the corresponding Assembly option;
`uploads: {}` clears only the `uploads` option. Legacy IOs configured in `fields`
remain uploads for compatibility. Positional files still use `file_0`,
`file_1`, and so on, and take precedence over named uploads with those names.
Upload values must respond to `read`; the names `params` and `signature` are reserved.
For rate-limit retries, in-memory uploads must also support `pos` and `seek`;
the SDK restores their original position. A non-seekable upload raises `IOError`
if a retry is needed, instead of sending consumed bytes again.

### 3. Parallel Assembly

Transloadit allows you to perform several processing steps in parallel. You
simply need to `use` other <dfn>Steps</dfn>. Following
[their example](https://transloadit.com/docs/#special-parameters):

```ruby
require 'transloadit'

transloadit = Transloadit.new(
  :key    => 'MY_TRANSLOADIT_KEY',
  :secret => 'MY_TRANSLOADIT_SECRET'
)

encode = transloadit.step 'encode', '/video/encode', { ... }
thumbs = transloadit.step 'thumbs', '/video/thumbs', { ... }
export = transloadit.step 'store',  '/s3/store',     { ... }

export.use [ encode, thumbs ]

transloadit.assembly(
  :steps => [ encode, thumbs, export ]
).create! open('/PATH/TO/FILE.mpg')
```

You can also tell a step to use the original uploaded file by passing the
Symbol `:original` instead of another step.

Check the YARD documentation for more information on using
[use](https://rubydoc.info/gems/transloadit/frames/Transloadit/Step#use-instance_method).

### 4. Creating an Assembly with Templates

Transloadit allows you to use custom [templates](https://github.com/transloadit/ruby-sdk/blob/main/README.md#8-templates)
for recurring encoding tasks. In order to use these do the following:

```ruby
require 'transloadit'

transloadit = Transloadit.new(
  :key    => 'MY_TRANSLOADIT_KEY',
  :secret => 'MY_TRANSLOADIT_SECRET'
)

transloadit.assembly(
  :template_id => 'MY_TEMPLATE_ID'
).create! open('/PATH/TO/FILE.mpg')
```

You can use your steps together with this template and even use variables.
The [Transloadit documentation](https://transloadit.com/docs/#passing-variables-into-a-template)
has some nice examples for that.

### 5. Using fields

Transloadit allows you to submit custom metadata that you'll get back in the
notification. `fields` is included once in the signed JSON Instructions and is
never duplicated as form fields. Numbers, booleans, arrays, objects, and null
retain their JSON types. You can use fields like the following:

```ruby
require 'transloadit'

transloadit = Transloadit.new(
  :key    => 'MY_TRANSLOADIT_KEY',
  :secret => 'MY_TRANSLOADIT_SECRET'
)

transloadit.assembly(
  :fields => {
    :tag => 'some_tag_name',
    :field_name => 'field_value'
  }
).create! open('/PATH/TO/FILE.mpg')
```

`create!(fields: metadata)` also sets custom fields and replaces any metadata
configured on the Assembly. Uploads and metadata may use the same name.

For compatibility, IO values passed directly in a `fields` hash still upload
under their field names throughout v4, but emit a deprecation warning. They are
excluded from JSON; other values in that hash remain custom metadata. Migrate
from `assembly(fields: {photo: file, count: 2})` to
`assembly(uploads: {photo: file}, fields: {count: 2})` before the next major release.
Explicit `uploads` take precedence over legacy IOs with the same name. Existing
`assembly(fields: {photo: file}).create!(fields: metadata)` calls continue working.

### 6. Notify URL

If you want to be notified when the processing is finished you can provide
a Notify URL for the <dfn>Assembly</dfn>.

```ruby
require 'transloadit'

transloadit = Transloadit.new(
  :key    => 'MY_TRANSLOADIT_KEY',
  :secret => 'MY_TRANSLOADIT_SECRET'
)

transloadit.assembly(
  :notify_url => 'https://example.com/processing_finished'
).create! open('/PATH/TO/FILE.mpg')
```

Verify a [Webhook](https://transloadit.com/docs/api/webhooks/) before trusting
its status. For the legacy SHA-1 `signature` form field, pass the decoded POST
form fields with the original `transloadit` JSON string.

```ruby
# The original POST form values, without parsing or reserializing the JSON first.
status = transloadit.verify_notification!(request.POST)
```

If your Auth Key sets `notification_signature_algo`, require the
`Transloadit-Signature` header and pass the configured algorithm. Here is a Rack
example for an Auth Key configured with `sha384`.

```ruby
status = transloadit.verify_notification!(
  request.POST,
  header_signature: request.get_header('HTTP_TRANSLOADIT_SIGNATURE'),
  algorithm: 'sha384'
)
```

Set `algorithm:` to `'sha256'` for a SHA-256 header. Setting it requires a valid
header for that algorithm, even when the form includes a valid legacy signature.
During migration you can pass the header without `algorithm:` to verify either
header algorithm when present and accept legacy deliveries when it is absent.

In Rails, pass `request.request_parameters` for the POST form fields and use
`request.headers['Transloadit-Signature']` for the header.

The helper accepts string or symbol form keys and also recognizes the `sha1:`
prefix on the legacy form field. It compares the HMAC in constant time and
raises `Transloadit::Exception::InvalidSignature` for missing, malformed, or
mismatched authentication. Configure the Auth Secret from a trusted source.
An absent secret raises `Transloadit::Exception::MissingSecret`. Authenticated
invalid JSON raises `MultiJson::ParseError`. Authenticated JSON without an
Assembly status code raises `Transloadit::Exception::InvalidNotification`.

Use the verified Assembly ID to process deliveries idempotently. Read it with
`status['assembly_id']` under the default MultiJson settings or
`status[:assembly_id]` if your application enables symbolized keys. Handle a
missing or null ID before updating any Assembly.

### 7. Other Assembly methods

Transloadit also provides methods to retrieve/replay <dfn>Assemblies</dfn> and their <dfn>Notifications</dfn>.

```ruby
require 'transloadit'

transloadit = Transloadit.new(
  :key    => 'MY_TRANSLOADIT_KEY',
  :secret => 'MY_TRANSLOADIT_SECRET'
)

assembly = transloadit.assembly

# returns a list of all assemblies
assembly.list

# returns a specific assembly
assembly.get 'MY_ASSEMBLY_ID'

# replays a specific assembly
response = assembly.replay 'MY_ASSEMBLY_ID'
# should return true if assembly is replaying and false otherwise.
response.replaying?

# returns all assembly notifications
assembly.get_notifications

# replays an assembly notification
assembly.replay_notification 'MY_ASSEMBLY_ID'
```

### 8. Templates

Transloadit provides a [templates api](https://transloadit.com/docs/#templates)
for recurring encoding tasks. Here's how you would create a <dfn>Template</dfn>:

```ruby
require 'transloadit'

transloadit = Transloadit.new(
  :key    => 'MY_TRANSLOADIT_KEY',
  :secret => 'MY_TRANSLOADIT_SECRET'
)

template = transloadit.template

# creates a new template
template.create(
  :name => 'TEMPLATE_NAME',
  :template => {
    "steps": {
      "encode": {
        "use": ":original",
        "robot": "/video/encode",
        "result": true
      }
    }
  }
)
```

There are also some other methods to retrieve, update and delete a <dfn>Template</dfn>.

```ruby
require 'transloadit'

transloadit = Transloadit.new(
  :key    => 'MY_TRANSLOADIT_KEY',
  :secret => 'MY_TRANSLOADIT_SECRET'
)

template = transloadit.template

# returns a list of all templates.
template.list

# returns a specific template.
template.get 'MY_TEMPLATE_ID'

# updates the template whose id is specified.
template.update(
  'MY_TEMPLATE_ID',
  :name => 'CHANGED_TEMPLATE_NAME',
  :template => {
    :steps => {
      :encode => {
        :use => ':original',
        :robot => '/video/merge'
      }
    }
  }
)

# deletes a specific template
template.delete 'MY_TEMPLATE_ID'
```

### 9. Getting Bill reports

If you want to retrieve your Transloadit account billing report for a particular month and year
you can use the `bill` method passing the required month and year like the following:

```ruby
require 'transloadit'

transloadit = Transloadit.new(
  :key    => 'MY_TRANSLOADIT_KEY',
  :secret => 'MY_TRANSLOADIT_SECRET'
)

# returns bill report for February, 2016.
transloadit.bill(2, 2016)
```

Not specifying the `month` or `year` would default to the current month or year.

### 10. Signing Smart CDN URLs

You can generate signed [Smart CDN](https://transloadit.com/services/content-delivery/) URLs using your Transloadit instance:

```ruby
require 'transloadit'

transloadit = Transloadit.new(
  :key    => 'MY_TRANSLOADIT_KEY',
  :secret => 'MY_TRANSLOADIT_SECRET'
)

# Generate a signed URL using instance credentials
url = transloadit.signed_smart_cdn_url(
  workspace: "MY_WORKSPACE",
  template: "MY_TEMPLATE",
  input: "avatars/jane.jpg"
)

# Add URL parameters
url = transloadit.signed_smart_cdn_url(
  workspace: "MY_WORKSPACE",
  template: "MY_TEMPLATE",
  input: "avatars/jane.jpg",
  url_params: {
    width: 100,
    height: 200
  }
)

# Set expiration time
url = transloadit.signed_smart_cdn_url(
  workspace: "MY_WORKSPACE",
  template: "MY_TEMPLATE",
  input: "avatars/jane.jpg",
  expire_at_ms: 1732550672867  # Specific timestamp
)
```

The generated URL will be signed using your Transloadit credentials and can be used to access files through the Smart CDN in a secure manner.

### 11. Rate limits

Transloadit enforces rate limits to guarantee that no customers are adversely affected by the usage
of any given customer. See [Rate Limiting](https://transloadit.com/docs/api/#rate-limiting).

While creating an <dfn>Assembly</dfn>, if a rate limit error is received, by default, 2 more attempts would be made for a successful response. If after these attempts the rate limit error persists, a `RateLimitReached` exception will be raised.

To change the number of attempts that will be made when creating an <dfn>Assembly</dfn>, you may pass the `tries` option to your <dfn>Assembly</dfn> like so.

```ruby
require 'transloadit'

transloadit = Transloadit.new(
  :key    => 'MY_TRANSLOADIT_KEY',
  :secret => 'MY_TRANSLOADIT_SECRET'
)

# would make one extra attempt after a failed attempt.
transloadit.assembly(:tries => 2).create! open('/PATH/TO/FILE.mpg')

# Would make no attempt at all. Your request would not be sent.
transloadit.assembly(:tries => 0).create! open('/PATH/TO/FILE.mpg')
```

### 12. Trusted API hosts and custom endpoints

Absolute URLs passed to `Transloadit::Request` or followed from an Assembly
response's `assembly_ssl_url` (`reload!` and `cancel!`) must use `https://` and
match a configured trusted host. Relative paths (such as `"/assemblies"`)
continue to resolve against the default `https://api2.transloadit.com/`
endpoint, and HTTP redirects are not followed.

By default, `Transloadit::Request.trusted_hosts` is `["*.transloadit.com"]`,
which covers production API and Assembly status hosts including multi-level
subdomains such as `api2-jane.transloadit.com` and `api2.jane.transloadit.com`.
Plain HTTP, lookalike suffixes, the apex domain (`transloadit.com`), embedded
userinfo, unconfigured non-default ports, and malformed or hostless Assembly
status URLs raise `ArgumentError` before any network request is made.

**Compatibility note:** Previous v4 releases accepted arbitrary absolute URLs
(including `http://`) in `Transloadit::Request`. Development domains
(`*.transloadit.dev`, `*.transloadit.work`) and custom HTTPS endpoints are now
opt-in and must be configured explicitly:

```ruby
# Allow Transloadit development domains or a custom HTTPS endpoint globally
Transloadit::Request.trusted_hosts = Transloadit::Request::DEFAULT_TRUSTED_HOSTS + [
  "*.transloadit.dev",
  "*.transloadit.work",
  "api2.example.test",
  "api2.example.test:8443"
]

# Restore the default trusted hosts (for example, in test teardown)
Transloadit::Request.reset_trusted_hosts!

# Or scope custom trusted hosts to a single Request without changing globals
Transloadit::Request.new(
  "https://api2.example.test/assemblies/123",
  "MY_TRANSLOADIT_SECRET",
  trusted_hosts: ["api2.example.test"]
).get
```

Plain `http://` is never accepted for absolute API URLs, even for configured
trusted hosts. Custom endpoints must use DNS hostnames (or IPv4 literals); IPv6
literal endpoints such as `[::1]` are not supported in `trusted_hosts`. Assembly
response helpers (`reload!` and `cancel!`) always validate `assembly_ssl_url`
against the global `Transloadit::Request.trusted_hosts` list, so custom or
development domains used with those helpers must be configured globally rather
than via per-request `trusted_hosts:`.

### 13. Timeouts

By default, the SDK sets no timeouts of its own. Faraday's global options and the
HTTP adapter decide; `Net::HTTP` normally allows 60 seconds each to connect, read,
and write. To set timeouts in seconds for one client, use `request_options`:

```ruby
transloadit = Transloadit.new(
  :key             => 'MY_TRANSLOADIT_KEY',
  :secret          => 'MY_TRANSLOADIT_SECRET',
  :request_options => { :open_timeout => 10, :timeout => 60 }
)
```

- `open_timeout` limits opening the connection.
- `read_timeout` limits each wait for data from the server.
- `write_timeout` limits each wait to send data to the server.
- `timeout` is the fallback for each of these three that is not set.

**A read timeout is not a limit on the total request time.** It restarts whenever
data arrives, so a slow but steady response can take much longer. The same goes for
`timeout` and for uploads with `write_timeout`.

The options apply to every request the client makes, including those of its
Assemblies, Templates, and Assembly responses (`reload!`, `cancel!`, and polling).
They are copied when the client is created and cannot be changed afterwards. Each
option you set replaces the same option in `Faraday.default_connection_options`;
other global options stay in effect. A `read_timeout` set there therefore still wins
over a client's `timeout`. A `nil` value counts as not set. Unknown names and other
values that are not positive numbers raise `ArgumentError`.

A timeout raises `Transloadit::Exception::RequestFailed`, with the Faraday error as
its `cause`. When it uses up the `timeout` of `reload_until_finished!`, that method
raises `Transloadit::Exception::ReloadTimeout` instead. The SDK does not retry a
timeout. The API may still have received the request, so a `create!` that timed out
can have created an <dfn>Assembly</dfn>.

## Example

A small sample tutorials of using the Transloadit Ruby SDK to optimize an image, encode MP3 audio, add ID3 tags,
and more can be found [here](https://github.com/transloadit/ruby-sdk/tree/main/examples).

## Documentation

Up-to-date YARD documentation is automatically generated. You can view the
docs for the <a href="https://rubydoc.info/gems/transloadit/frames" rel="canonical">released gem</a> or
for the latest [git main](https://rubydoc.info/github/transloadit/ruby-sdk/main/frames).

## Compatibility

Please see [ci.yml](https://github.com/transloadit/ruby-sdk/tree/main/.github/workflows/ci.yml) for a list of supported ruby versions. It may also work on older Rubies, but support for those is not guaranteed. If it doesn't work on one of the officially supported Rubies, please file a
[bug report](https://github.com/transloadit/ruby-sdk/issues). Compatibility patches for other Rubies are welcome.

### Ruby 2.x

If you still need support for Ruby 2.x, 2.0.1 is the last version that supports it.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for local development, testing, and release instructions.
