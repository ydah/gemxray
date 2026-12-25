# frozen_string_literal: true

module GemXray
  class LicenseFetcher
    GemLicenseInfo = Struct.new(:name, :version, :licenses, :source, :homepage, keyword_init: true)

    RUBYGEMS_API = "https://rubygems.org/api/v1/gems/"
    RUBYGEMS_VERSION_API = "https://rubygems.org/api/v2/rubygems/%<name>s/versions/%<version>s.json"
    GEMSPEC_LICENSE_PATTERN = /^[^#\n]*\.licenses?\s*=\s*(.+)$/.freeze

    def initialize(http: HttpClient.new, license_file: LicenseFile.new)
      @http = http
      @license_file = license_file
    end

    def fetch(gem_name, version: nil, published: true, gemspec_url: nil)
      declared = declared_license(gem_name, version, published, gemspec_url)
      return declared if declared.licenses.any?

      licenses = licenses_from_text(gem_name, declared, published)
      licenses.empty? ? declared : GemLicenseInfo.new(**declared.to_h, licenses: licenses, source: :license_file)
    end

    private

    def declared_license(gem_name, version, published, gemspec_url)
      from_local_spec(gem_name, version) || (from_rubygems_api(gem_name, version) if published) ||
        (from_gemspec(gem_name, version, gemspec_url) if gemspec_url) ||
        GemLicenseInfo.new(name: gem_name, version: version&.to_s, licenses: [], source: :unknown, homepage: nil)
    end

    def licenses_from_text(gem_name, declared, published)
      spec = find_local_spec(gem_name, declared.version)
      return @license_file.licenses_in(spec.full_gem_path) if spec

      published ? @license_file.licenses_of(gem_name, declared.version) : []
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

    # The gemspec is code from elsewhere, so it is only read and never run.
    def from_gemspec(gem_name, version, url)
      response = @http.get(url)
      return unless response.success?

      value = response.body.dup.force_encoding("utf-8").scrub[GEMSPEC_LICENSE_PATTERN, 1].to_s
      words = value[/\A%w[\[({](.*?)[\])}]/, 1]
      GemLicenseInfo.new(
        name: gem_name,
        version: version&.to_s,
        licenses: words ? words.split : value.scan(/["']([^"']+)["']/).flatten,
        source: :github,
        homepage: nil
      )
    end

    def normalize_licenses(licenses)
      Array(licenses).map(&:to_s).reject(&:empty?).uniq
    end
  end
end
