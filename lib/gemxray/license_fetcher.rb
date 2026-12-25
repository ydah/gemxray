# frozen_string_literal: true

begin
  require "rubygems/safe_marshal"
rescue LoadError
  # RubyGems before 3.5 cannot read published gemspecs safely, so the API has to do.
end

module GemXray
  class LicenseFetcher
    GemLicenseInfo = Struct.new(:name, :version, :licenses, :source, :homepage, keyword_init: true)

    RUBYGEMS_API = "https://rubygems.org/api/v1/gems/"
    RUBYGEMS_VERSION_API = "https://rubygems.org/api/v2/rubygems/%<name>s/versions/%<version>s.json"
    PUBLISHED_GEMSPEC_URL = "https://index.rubygems.org/quick/Marshal.4.8/%<name>s-%<version>s.gemspec.rz"
    GEMSPEC_URL = "https://raw.githubusercontent.com/%<owner_repo>s/%<revision>s/%<name>s.gemspec"
    GEMSPEC_LICENSE_PATTERN = /^[^#\n]*\.licenses?\s*=\s*(.+)$/.freeze

    def initialize(http: HttpClient.new, license_file: LicenseFile.new, github_source: GithubSource.new)
      @http = http
      @license_file = license_file
      @github_source = github_source
    end

    # +github+ is the repository and the revision of a gem that is installed from there instead of a release.
    def fetch(gem_name, version: nil, published: true, github: nil)
      declared = declared_license(gem_name, version, published, github)
      return declared if declared.licenses.any?

      licenses = licenses_from_text(gem_name, declared, published, github)
      licenses.empty? ? declared : GemLicenseInfo.new(**declared.to_h, licenses: licenses, source: :license_file)
    end

    private

    def declared_license(gem_name, version, published, github)
      from_local_spec(gem_name, version) ||
        (from_published_gemspec(gem_name, version) || from_rubygems_api(gem_name, version) if published) ||
        (from_gemspec(gem_name, version, github) if github) ||
        GemLicenseInfo.new(name: gem_name, version: version&.to_s, licenses: [], source: :unknown, homepage: nil)
    end

    def licenses_from_text(gem_name, declared, published, github)
      spec = find_local_spec(gem_name, declared.version)
      return @license_file.licenses_in(spec.full_gem_path) if spec

      return @license_file.licenses_of(gem_name, declared.version) if published

      package = repository_package(gem_name, github)
      package ? @license_file.licenses_in(package.full_gem_path) : []
    end

    def repository_package(gem_name, github)
      github && @github_source.package(gem_name, *github)
    rescue SystemCallError, SocketError, IOError, Timeout::Error, OpenSSL::SSL::SSLError, Zlib::Error
      nil
    end

    def from_local_spec(gem_name, version)
      spec = find_local_spec(gem_name, version)
      return unless spec

      GemLicenseInfo.new(
        name: gem_name,
        version: spec.version.to_s,
        licenses: normalize_licenses(spec.licenses),
        source: :local,
        homepage: spec.homepage
      )
    end

    def find_local_spec(gem_name, version)
      return Gem::Specification.find_by_name(gem_name) unless version

      requirement = Gem::Requirement.new(version.to_s.split(","))
      Gem::Specification.find_all_by_name(gem_name).find { |spec| requirement.satisfied_by?(spec.version) }
    rescue Gem::MissingSpecError, Gem::Requirement::BadRequirementError
      nil
    end

    # RubyGems.org limits the requests to its API, but not to these files.
    def from_published_gemspec(gem_name, version)
      return unless defined?(Gem::SafeMarshal) && version && Gem::Version.correct?(version.to_s)

      response = @http.get(format(PUBLISHED_GEMSPEC_URL, name: gem_name, version: version))
      return unless response.success?

      spec = Gem::SafeMarshal.safe_load(Zlib::Inflate.inflate(response.body))
      homepage = [spec.metadata["homepage_uri"], spec.homepage].find { |url| !url.to_s.empty? }
      GemLicenseInfo.new(
        name: gem_name,
        version: spec.version.to_s,
        licenses: normalize_licenses(spec.licenses),
        source: :rubygems,
        homepage: homepage || "https://rubygems.org/gems/#{gem_name}"
      )
    rescue StandardError
      nil
    end

    # The latest release may have another license, so it only stands in when the exact version is unknown.
    def from_rubygems_api(gem_name, version)
      if version && Gem::Version.correct?(version.to_s)
        data = @http.get(format(RUBYGEMS_VERSION_API, name: gem_name, version: version)).json
      end
      data ||= @http.get("#{RUBYGEMS_API}#{gem_name}.json").json
      return unless data

      GemLicenseInfo.new(
        name: gem_name,
        version: data["version"],
        licenses: normalize_licenses(data["licenses"]),
        source: :rubygems,
        homepage: data["homepage_uri"] || data["project_uri"]
      )
    end

    # The file may have another name or be in a subdirectory. Only then is the whole repository needed.
    def from_gemspec(gem_name, version, github)
      owner_repo, revision = github
      response = @http.get(format(GEMSPEC_URL, owner_repo: owner_repo, revision: revision, name: gem_name))
      package = repository_package(gem_name, github) unless response.success?
      return unless response.success? || package

      GemLicenseInfo.new(
        name: gem_name,
        version: version&.to_s,
        licenses: licenses_in_gemspec(package ? File.binread(package.gemspec_path) : response.body),
        source: :github,
        homepage: nil
      )
    end

    # The gemspec is code from elsewhere, so it is only read and never run.
    def licenses_in_gemspec(content)
      value = content.dup.force_encoding("utf-8").scrub[GEMSPEC_LICENSE_PATTERN, 1].to_s
      words = value[/\A%w[\[({](.*?)[\])}]/, 1]
      words ? words.split : value.scan(/["']([^"']+)["']/).flatten
    end

    # RubyGems 3.5 nests the licenses of a published gemspec in another array.
    def normalize_licenses(licenses)
      Array(licenses).flatten.map(&:to_s).reject(&:empty?).uniq
    end
  end
end
