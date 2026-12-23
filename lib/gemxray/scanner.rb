# frozen_string_literal: true

module GemXray
  class Scanner
    ANALYZERS = {
      unused: GemXray::Analyzers::UnusedAnalyzer,
      redundant: GemXray::Analyzers::RedundantAnalyzer,
      version: GemXray::Analyzers::VersionAnalyzer,
      missing: GemXray::Analyzers::MissingAnalyzer,
      license: GemXray::Analyzers::LicenseAnalyzer,
      archive: GemXray::Analyzers::ArchiveAnalyzer,
      security: GemXray::Analyzers::SecurityAnalyzer,
      deprecated: GemXray::Analyzers::DeprecatedAnalyzer,
      unmaintained: GemXray::Analyzers::UnmaintainedAnalyzer
    }.freeze
    # The analyzers behind Result::CLEANUP_REASON_TYPES. None of them needs a lookup per gem on GitHub or RubyGems.
    CLEANUP_ANALYZERS = %i[unused redundant version].freeze

    def initialize(config, cleanup_only: false)
      @config = config
      @cleanup_only = cleanup_only
      @gemfile_parser = GemfileParser.new(config.gemfile_path, ruby_version: config.ruby_version)
    end

    def run
      gems = gemfile_parser.parse
      http = HttpClient.new(cache_ttl: config.cache_ttl)
      analyzers = build_analyzers(http)
      results = analyzers.flat_map { |analyzer| analyzer.analyze(gems) }
      merged_results = merge_results(results)

      merged_results.each do |result|
        override = config.override_severity_for(result.gem_name)
        result.severity = override if override
      end

      filtered = merged_results.select { |result| config.severity_in_scope?(result.severity) }
      sorted = filtered.sort_by { |result| [result.severity_order, result.gem_name] }

      Report.new(
        version: GemXray::VERSION,
        ruby_version: gemfile_parser.ruby_version,
        rails_version: gemfile_parser.rails_version(gems),
        scanned_at: Time.now.iso8601,
        results: sorted,
        warnings: config.warnings + gemfile_parser.warnings + analyzers.flat_map(&:warnings) + failure_warnings(http)
      )
    ensure
      http&.close
    end

    private

    attr_reader :config, :gemfile_parser

    def failure_warnings(http)
      http.failures.map do |(host, reason), count|
        hint = "; set GITHUB_TOKEN to raise the limit" if [host, reason] == HttpClient::GITHUB_RATE_LIMIT
        "results may be incomplete, failed lookups on #{host}: #{count} (#{reason}#{hint})"
      end
    end

    def build_analyzers(http)
      selected = selected_analyzers
      selected &= CLEANUP_ANALYZERS if @cleanup_only
      code_snapshot = CodeScanner.new(config).scan if selected.intersect?(%i[unused missing])
      dependency_resolver = DependencyResolver.new(gemfile_parser.dependency_tree)
      stdgems_client = StdgemsClient.new
      rails_knowledge = RailsKnowledge.new
      gem_metadata_resolver = GemMetadataResolver.new

      selected.map do |type|
        ANALYZERS.fetch(type).new(
          config: config,
          gemfile_parser: gemfile_parser,
          code_snapshot: code_snapshot,
          dependency_resolver: dependency_resolver,
          stdgems_client: stdgems_client,
          rails_knowledge: rails_knowledge,
          gem_metadata_resolver: gem_metadata_resolver,
          http: http
        )
      end
    end

    def selected_analyzers
      unknown = [*config.only, *config.except].uniq - ANALYZERS.keys
      unless unknown.empty?
        raise Error, "unknown analyzer: #{unknown.join(', ')} (available: #{ANALYZERS.keys.join(', ')})"
      end

      (config.only || enabled_analyzers) - config.except
    end

    def enabled_analyzers
      ANALYZERS.keys.select do |type|
        case type
        when :license then config.license_enabled?
        when :archive then config.archive_enabled?
        when :security then config.security_enabled?
        when :deprecated then config.deprecated_enabled?
        when :unmaintained then config.unmaintained_enabled?
        else true
        end
      end
    end

    def merge_results(results)
      results.each_with_object({}) do |result, merged|
        merged[result.gem_name] =
          if merged.key?(result.gem_name)
            merged[result.gem_name].merge!(result)
          else
            result
          end
      end.values
    end
  end
end
