# frozen_string_literal: true

require "zlib"
begin
  require "rubygems/safe_marshal"
rescue LoadError
  # RubyGems before 3.5 cannot read published gemspecs safely, so there is only the API.
end

module GemXray
  # What RubyGems.org tells about a gem in static files, for which there is no rate limit as for its API.
  class PublishedGems
    INDEX_URL = "https://index.rubygems.org/info/%<name>s"
    GEMSPEC_URL = "https://index.rubygems.org/quick/Marshal.4.8/%<name>s-%<version>s.gemspec.rz"

    def initialize(http)
      @http = http
    end

    # Each line starts with a version, followed by "-" and the platform unless the package suits all platforms.
    # Versions that only exist for certain platforms are left out.
    def versions(gem_name)
      response = @http.get(format(INDEX_URL, name: gem_name))
      return [] unless response.success?

      response.body.lines.map { |line| line.split.first.to_s }.grep(/\A\d[\w.]*\z/).map { |version| Gem::Version.new(version) }
    end

    # nil when the file is missing or cannot be read, so callers need another way to find out.
    def spec(gem_name, version)
      return unless defined?(Gem::SafeMarshal) && version && Gem::Version.correct?(version.to_s)

      response = @http.get(format(GEMSPEC_URL, name: gem_name, version: version))
      return unless response.success?

      # Gemspecs from before RubyGems 2.0 have no metadata.
      Gem::SafeMarshal.safe_load(Zlib::Inflate.inflate(response.body)).tap { |spec| spec.metadata ||= {} }
    rescue StandardError
      nil
    end

    def latest_spec(gem_name)
      return unless defined?(Gem::SafeMarshal)

      all = versions(gem_name)
      spec(gem_name, all.reject(&:prerelease?).max || all.max)
    end
  end
end
