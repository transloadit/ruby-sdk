$:.unshift File.expand_path("../lib", __FILE__)

require "transloadit/version"

Gem::Specification.new do |gem|
  gem.name = "transloadit"
  gem.version = Transloadit::VERSION
  gem.platform = Gem::Platform::RUBY

  gem.authors = ["Stephen Touset", "Robin Mehner", "Kevin van Zonneveld"]
  gem.email = %w[stephen@touset.org robin@coding-robin.de kevin@transloadit.com]
  gem.homepage = "https://github.com/transloadit/ruby-sdk/"
  gem.license = "MIT"

  gem.summary = "Official Ruby gem for Transloadit"
  gem.description = "The transloadit gem allows you to automate uploading files through the Transloadit REST API"

  gem.required_rubygems_version = ">= 2.2.0"
  gem.required_ruby_version = ">= 3.1.0"

  gem.files = `git ls-files`.split("\n")
  # A worktree or container without the real .git makes git ls-files empty; never publish an empty gem.
  raise "transloadit.gemspec: git ls-files returned no files; build from a full git checkout" if gem.files.empty?
  gem.require_paths = %w[lib]

  gem.add_dependency "faraday", ">= 2.0", "< 3.0"
  gem.add_dependency "faraday-multipart", "~> 1.0"
  # Ruby 3.1 uses MultiJson 1.19, whose positional parse options are incompatible with JSON 3.
  gem.add_dependency "json", "< 3.0"
  gem.add_dependency "multi_json"
  gem.add_dependency "mime-types"

  gem.add_development_dependency "rake"
  gem.add_development_dependency "minitest"
  gem.add_development_dependency "simplecov"
  gem.add_development_dependency "standard", ">= 1.54"

  gem.add_development_dependency "vcr", ">= 6.4"
  gem.add_development_dependency "webmock"

  gem.add_development_dependency "yard"
  gem.add_development_dependency "kramdown" # for YARD rdoc formatting
end
