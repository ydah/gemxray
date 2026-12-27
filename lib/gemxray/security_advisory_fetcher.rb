# frozen_string_literal: true

require "date"
require "fileutils"
require "json"
require "rubygems/package"
require "stringio"
require "yaml"
require "zlib"

module GemXray
  class SecurityAdvisoryFetcher
    UnavailableError = Class.new(Error)

    CACHE_TTL = 86_400
    # New vulnerabilities should not stay unnoticed for a day, and asking whether there are any is cheap.
    RECHECK_AFTER = 3600
    # Where the cache keeps the ETag of the archive. No gem has an empty name.
    ETAG = ""
    ARCHIVE_URL = "https://codeload.github.com/rubysec/ruby-advisory-db/tar.gz/refs/heads/master"
    # The directory of the advisories about Ruby itself. No gem has a slash in its name.
    RUBY = "rubies/ruby"
    ENTRY_PATTERN = %r{\A[^/]+/(?:gems/([^/]+)|(#{RUBY}))/[^/]+\.ya?ml\z}.freeze

    Advisory = Struct.new(
      :gem_name,
      :id,
      :url,
      :title,
      :cve,
      :ghsa,
      :osvdb,
      :patched_versions,
      :unaffected_versions,
      :cvss,
      :platform,
      keyword_init: true
    ) do
      def identifier
        normalized = normalized_cve
        return normalized unless normalized.empty?
        return "GHSA-#{ghsa.to_s.delete_prefix('GHSA-')}" unless ghsa.to_s.empty?
        return id.to_s unless id.to_s.empty?
        return "OSVDB-#{osvdb}" unless osvdb.to_s.empty?

        title.to_s.empty? ? "advisory" : title.to_s
      end

      def identifiers
        [normalized_cve, ("GHSA-#{ghsa.to_s.delete_prefix('GHSA-')}" if ghsa), ("OSVDB-#{osvdb}" if osvdb), id.to_s]
          .compact.reject(&:empty?).map(&:upcase)
      end

      def vulnerable?(version)
        gem_version = Gem::Version.new(version.to_s)
        return false if requirement_set_satisfied?(unaffected_versions, gem_version)
        return false if patched_versions.any? && requirement_set_satisfied?(patched_versions, gem_version)

        true
      end

      # The rating scale of CVSS 3 and 4. Older scores use it as well.
      def cvss_text
        return unless cvss

        rating = { 9.0 => "critical", 7.0 => "high", 4.0 => "medium" }.find { |minimum, _| cvss >= minimum }&.last || "low"
        "CVSS #{cvss} #{rating}"
      end

      def patched_versions_text
        patched_versions.empty? ? "no patched version listed" : patched_versions.join(" or ")
      end

      # The versions that the requirements name, of which some may still be vulnerable.
      def named_fixes
        patched_versions.join(",").scan(/(?:>=|~>|(?<![<>!~])=)\s*(\d[\w.]*)/).flatten.map { |version| Gem::Version.new(version) }
      end

      private

      def normalized_cve
        text = cve.to_s.strip
        return "" if text.empty?

        text.start_with?("CVE-") ? text : "CVE-#{text}"
      end

      def requirement_set_satisfied?(requirements, version)
        Array(requirements).any? { |requirement| requirement_satisfied?(requirement, version) }
      end

      def requirement_satisfied?(requirement, version)
        @parsed ||= {}
        parts = @parsed[requirement] ||= requirement.to_s.split(",").map(&:strip).reject(&:empty?).map { |part| Gem::Requirement.new(part) }
        parts.any? && parts.all? { |part| part.satisfied_by?(version) }
      end
    end

    def initialize(advisory_db_path: nil, cache_dir: Cache.directory("security"),
                   cache_ttl: CACHE_TTL, http: HttpClient.new, warnings: [])
      @advisory_db_path = advisory_db_path.to_s
      @cache_dir = cache_dir
      @cache_ttl = cache_ttl.to_i
      @http = http
      @warnings = warnings
    end

    # An unavailable database raises, because an empty answer would read as "not vulnerable".
    def fetch(gem_name)
      documents_for(gem_name.to_s).filter_map { |body| parse_advisory(gem_name, body) }
    end

    private

    attr_reader :advisory_db_path, :cache_dir, :cache_ttl, :http, :warnings

    def documents_for(gem_name)
      return database.fetch(gem_name, []) if advisory_db_path.empty?

      gems_dir = File.join(advisory_db_path, "gems")
      raise Error, "no ruby-advisory-db checkout found at #{advisory_db_path}" unless Dir.exist?(gems_dir)

      directory = gem_name == RUBY ? File.join(advisory_db_path, RUBY) : File.join(gems_dir, gem_name)
      Dir[File.join(directory, "*.{yml,yaml}")].sort.map { |path| File.read(path, encoding: "utf-8").scrub }
    end

    # Maps gem names to their raw advisory documents. Only the needed ones are parsed.
    def database
      @database ||= read_cache(max_age: [cache_ttl, RECHECK_AFTER].min) || download || outdated_cache ||
                    raise(UnavailableError, "ruby-advisory-db could not be downloaded, so no vulnerabilities were checked")
    end

    def outdated_cache
      read_cache&.tap do
        date = File.mtime(cache_path).strftime("%Y-%m-%d")
        warnings << "ruby-advisory-db could not be updated, so vulnerabilities published since #{date} may be missing"
      end
    end

    def download
      kept = read_cache
      response = http.download(ARCHIVE_URL, etag: kept&.fetch(ETAG, nil))
      return keep(kept) if response.code == 304
      return unless response.success?

      unpack(response.body).merge(ETAG => response.etag).tap { |documents| write_cache(documents) if cache_ttl.positive? }
    rescue Zlib::Error, Gem::Package::Error
      nil
    end

    def keep(documents)
      FileUtils.touch(cache_path)
      documents
    rescue SystemCallError
      documents
    end

    def unpack(archive)
      documents = Hash.new { |hash, name| hash[name] = [] }.merge(RUBY => [])
      Gem::Package::TarReader.new(Zlib::GzipReader.new(StringIO.new(archive))).each do |entry|
        gem_name = entry.full_name.match(ENTRY_PATTERN)&.captures&.compact&.first
        documents[gem_name] << entry.read.to_s.force_encoding("utf-8").scrub if gem_name
      end
      documents.default = nil
      documents
    end

    def read_cache(max_age: nil)
      return unless cache_ttl.positive? && File.exist?(cache_path)
      return if max_age && Time.now - File.mtime(cache_path) > max_age

      # Earlier versions of gemxray left out the advisories about Ruby.
      JSON.parse(File.read(cache_path, encoding: "utf-8")).then { |documents| documents if documents.key?(RUBY) }
    rescue SystemCallError, JSON::ParserError
      nil
    end

    def write_cache(documents)
      FileUtils.mkdir_p(cache_dir)
      temporary = "#{cache_path}.#{Process.pid}"
      File.write(temporary, JSON.generate(documents))
      File.rename(temporary, cache_path)
    rescue SystemCallError
      nil
    end

    def cache_path
      File.join(cache_dir, "ruby-advisory-db.json")
    end

    # Skipping an advisory without a word would read as "not vulnerable", too.
    def parse_advisory(gem_name, body)
      payload = YAML.safe_load(body, permitted_classes: [Date, Time], aliases: true)
      raise ArgumentError, "it is not a mapping" unless payload.is_a?(Hash)

      Advisory.new(
        gem_name: payload["gem"],
        id: payload["id"],
        url: payload["url"],
        title: payload["title"],
        cve: payload["cve"],
        ghsa: payload["ghsa"],
        osvdb: payload["osvdb"],
        patched_versions: version_list(payload["patched_versions"]),
        unaffected_versions: version_list(payload["unaffected_versions"]),
        platform: payload["platform"],
        cvss: payload.values_at("cvss_v4", "cvss_v3", "cvss_v2").grep(Numeric).first&.to_f
      )
    rescue Psych::Exception, ArgumentError => e
      name = ["advisory", body[/^(?:cve|ghsa|id):\s*(\S+)/, 1]].compact.join(" ")
      warnings << "#{name} for #{File.basename(gem_name)} could not be read, so it was not checked: #{e.message}"
      nil
    end

    def version_list(value)
      Array(value).map(&:to_s).map(&:strip).reject(&:empty?).each { |text| Gem::Requirement.new(text.split(",")) }
    end
  end
end
