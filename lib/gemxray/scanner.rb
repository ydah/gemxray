# frozen_string_literal: true

module GemXray
  class Scanner
    include Concurrent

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
      @http = HttpClient.new(cache_ttl: config.cache_ttl)
    end

    def run
      gemfile_parser.expose_bundle
      @config = config.ignoring(gemfile_parser.ignored_analyzers)
      gems = gemfile_parser.parse
      selected = selected_analyzers
      analyzers = build_analyzers(selected)
      results = concurrent_filter_map(selected.zip(analyzers)) do |type, analyzer|
        analyzer.analyze(gems).reject { |result| config.ignored_analyzers(result.gem_name).include?(type) }
      end.flatten(1)
      merged_results = merge_results(results)

      merged_results.each do |result|
        override = config.override_severity_for(result.gem_name)
        result.severity = override if override
      end

      filtered = merged_results.select { |result| config.severity_in_scope?(result.severity) }
      sorted = filtered.sort_by(&:sort_key)

      Report.new(
        version: GemXray::VERSION,
        ruby_version: gemfile_parser.ruby_version,
        rails_version: gemfile_parser.rails_version(gems),
        scanned_at: Time.now.iso8601,
        results: sorted,
        warnings: config.warnings + gemfile_parser.warnings + analyzers.flat_map(&:warnings) +
                  gem_metadata_resolver.warnings + http.failure_messages
      )
    ensure
      http.close
    end

    # Gems of another Gemfile that the code in the directory of the configuration does not use.
    def unused_names(gemfile_path:)
      @gemfile_parser = GemfileParser.new(gemfile_path, ruby_version: config.ruby_version)
      gemfile_parser.expose_bundle
      build_analyzers([:unused]).first.analyze(gemfile_parser.parse).map(&:gem_name)
    ensure
      http.close
    end

    private

    attr_reader :config, :gemfile_parser, :http

    def gem_metadata_resolver
      @gem_metadata_resolver ||= GemMetadataResolver.new(
        unpublished: gemfile_parser.unpublished_gems, github_revisions: gemfile_parser.github_revisions, http: http
      )
    end

    def build_analyzers(selected)
      if selected.intersect?(%i[unused redundant missing])
        code_snapshot = CodeScanner.new(config, gem_names: gemfile_parser.parse.map(&:name)).scan
      end
      dependency_resolver = DependencyResolver.new(gemfile_parser.dependency_tree)
      stdgems_client = StdgemsClient.new
      rails_knowledge = RailsKnowledge.new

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
      ignored = config.overrides.keys.flat_map { |gem_name| config.ignored_analyzers(gem_name) }
      unknown = [*config.only, *config.except, *ignored].uniq - ANALYZERS.keys
      unless unknown.empty?
        raise Error, "unknown analyzer: #{unknown.join(', ')} (available: #{ANALYZERS.keys.join(', ')})"
      end

      selected = (config.only || enabled_analyzers) - config.except
      @cleanup_only ? selected & CLEANUP_ANALYZERS : selected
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
