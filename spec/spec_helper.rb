# frozen_string_literal: true

require "fileutils"
require "json"
require "tmpdir"

require "gemxray"

# Answers from a { url => body or [code, body] } table and records what was asked.
class FakeHttp
  attr_reader :requests, :routes

  def initialize(routes = {})
    @routes = routes
    @requests = []
  end

  def reachable?(_uri) = true

  def get(url, token: nil)
    @requests << url
    code, body = @routes.fetch(url, 404)
    code, body = 200, code if code.is_a?(String) || code.is_a?(Hash)
    body = JSON.generate(body) if body.is_a?(Hash)
    error = "rate limit exceeded" if code == 403
    GemXray::HttpClient::Response.new(code: code, body: body, error: error)
  end

  def refresh(url) = get(url)

  def download(url, etag: nil)
    known = "etag of #{@routes[url].hash}"
    return GemXray::HttpClient::Response.new(code: 304) if etag == known

    get(url).tap { |response| response.etag = known }
  end
end

module ProjectFixtureHelper
  def with_project(files)
    Dir.mktmpdir("gemxray") do |dir|
      files.each do |path, content|
        absolute_path = File.join(dir, path)
        FileUtils.mkdir_p(File.dirname(absolute_path))
        File.write(absolute_path, content)
      end
      yield dir
    end
  end

  # Makes gems look installed, given as { name => { "lib-relative/path.rb" => source } }.
  def stub_installed_gems(gems, executables = [], version = "1.0.0")
    root = Dir.mktmpdir("gems", SPEC_HOME)
    gems.each do |name, files|
      files.each do |path, content|
        target = File.join(root, name, "lib", path)
        FileUtils.mkdir_p(File.dirname(target))
        File.write(target, content)
      end
    end
    allow(Gem::Specification).to receive(:find_all_by_name).and_wrap_original do |original, name|
      next original.call(name) unless gems.key?(name)

      spec = Gem::Specification.new(name, version) { |config| config.executables = executables }
      allow(spec).to receive(:full_gem_path).and_return(File.join(root, name))
      [spec]
    end
  end

  def sample_project_files
    {
      "Gemfile" => <<~RUBY,
        source "https://rubygems.org"

        gem "rails", "~> 7.1"
        gem "mail"
        gem "net-imap"

        group :development, :test do
          gem "rspec"
          gem "awesome_print"
        end
      RUBY
      "Gemfile.lock" => <<~LOCK,
        GEM
          remote: https://rubygems.org/
          specs:
            actionmailer (7.1.3)
              actionpack (= 7.1.3)
              activejob (= 7.1.3)
              mail (>= 2.8.1)
            actionpack (7.1.3)
            activejob (7.1.3)
            mail (2.8.1)
              net-imap
              net-pop
              net-smtp
            net-imap (0.4.9)
            net-pop (0.1.2)
            net-smtp (0.5.0)
            rails (7.1.3)
              actionmailer (= 7.1.3)

        PLATFORMS
          ruby

        DEPENDENCIES
          awesome_print
          mail
          net-imap
          rails (~> 7.1)
          rspec

        RUBY VERSION
           ruby 3.2.2p53

        BUNDLED WITH
           2.5.10
      LOCK
      "config/application.rb" => <<~RUBY,
        # frozen_string_literal: true

        require "rails"

        module DemoApp
          class Application < Rails::Application
          end
        end
      RUBY
      "app/mailers/user_mailer.rb" => <<~RUBY,
        # frozen_string_literal: true

        Mail::Message.new
      RUBY
    }
  end

  def multiline_project_files
    {
      "Gemfile" => <<~RUBY,
        source "https://rubygems.org"

        gem "rails", "~> 7.1"
        gem "mail",
          require: ["mail"],
          group: :production
        gem "fancy_tool",
          github: "example/fancy_tool",
          require: false

        group :development, :test do
          gem "awesome_print",
            require: false
        end
      RUBY
      "Gemfile.lock" => <<~LOCK,
        GEM
          remote: https://rubygems.org/
          specs:
            actionmailer (7.1.3)
              mail (>= 2.8.1)
            awesome_print (1.9.2)
            fancy_tool (1.0.0)
            mail (2.8.1)
            rails (7.1.3)
              actionmailer (= 7.1.3)

        PLATFORMS
          ruby

        DEPENDENCIES
          awesome_print
          fancy_tool!
          mail
          rails (~> 7.1)

        RUBY VERSION
           ruby 3.2.2p53

        BUNDLED WITH
           2.5.10
      LOCK
      "config/application.rb" => <<~RUBY,
        require "rails"
        Mail::Message
      RUBY
    }
  end

  def incompatible_redundant_project_files
    {
      "Gemfile" => <<~RUBY,
        source "https://rubygems.org"

        gem "mail", "~> 3.0"
        gem "net-imap"
        gem "rails", "~> 7.1"
      RUBY
      "Gemfile.lock" => <<~LOCK,
        GEM
          remote: https://rubygems.org/
          specs:
            actionmailer (7.1.3)
              mail (>= 2.8.1)
            mail (2.8.1)
              net-imap
            net-imap (0.4.9)
            rails (7.1.3)
              actionmailer (= 7.1.3)

        PLATFORMS
          ruby

        DEPENDENCIES
          mail (~> 3.0)
          net-imap
          rails (~> 7.1)

        RUBY VERSION
           ruby 3.2.2p53

        BUNDLED WITH
           2.5.10
      LOCK
      "config/application.rb" => "require \"rails\"\n"
    }
  end

  def build_config(project_dir, **options)
    config_path = File.join(project_dir, ".gemxray.yml")
    paths = { gemfile_path: File.join(project_dir, "Gemfile") }
    paths[:config_path] = config_path if File.exist?(config_path)
    GemXray::Config.load(paths.merge(options))
  end
end

# Keep caches written by the suite out of the real home directory.
SPEC_HOME = Dir.mktmpdir("gemxray-home")
ENV["HOME"] = SPEC_HOME
at_exit { FileUtils.remove_entry(SPEC_HOME) }

RSpec.configure do |config|
  # Examples must not depend on the network; those that need a response stub it themselves.
  config.before do
    stub_const("GemXray::HttpClient::MIN_INTERVALS", {})
    stub_const("GemXray::HttpClient::RETRY_DELAY", 0)
    # Otherwise, examples would start to fail when the versions in them reach their end of life.
    allow(Date).to receive(:today).and_return(Date.new(2010))
    offline = SocketError.new("network access is disabled in specs")
    allow(Net::HTTP).to receive(:start).and_raise(offline)
    allow(Net::HTTP).to receive(:get_response).and_raise(offline)
    # Specs provide the packages of gems without a server.
    allow(GemXray::HttpClient).to receive(:answers?).and_return(true)
    allow(Gem::RemoteFetcher).to receive_messages(%i[fetcher new].product([
      instance_double(Gem::RemoteFetcher).tap do |fetcher|
        failure = Gem::RemoteFetcher::FetchError.new(offline.message, "https://rubygems.org/")
        allow(fetcher).to receive(:download).and_raise(failure)
        allow(fetcher).to receive(:fetch_path).and_raise(failure)
      end
    ]).to_h)
    allow(Gem::SpecFetcher).to receive(:fetcher).and_return(
      instance_double(Gem::SpecFetcher, spec_for_dependency: [[], [Gem::SourceFetchProblem.new(nil, offline)]])
    )
  end

  # Enable flags like --only-failures and --next-failure
  config.example_status_persistence_file_path = ".rspec_status"

  # Disable RSpec exposing methods globally on `Module` and `main`
  config.disable_monkey_patching!

  config.expect_with :rspec do |c|
    c.syntax = :expect
  end

  config.include(ProjectFixtureHelper)
end
