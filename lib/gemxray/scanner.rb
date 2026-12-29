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
    NEED_LOCKFILE = %i[redundant missing].freeze

    def initialize(config, cleanup_only: false)
      @config = config
      @cleanup_only = cleanup_only
      @gemfile_parser = GemfileParser.new(config.gemfile_path, ruby_version: config.ruby_version, rails_version: config.rails_version)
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

      gemfile_option = GemXray.gemfile_option(config.gemfile_path)
      merged_results.each do |result|
        result.add_to_commands(gemfile_option) if gemfile_option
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
        warnings: config.warnings + config.misspelled_gem_warnings(gems.map(&:name) | gemfile_parser.locked_versions.keys) +
                  gemfile_parser.warnings + lockfile_warnings(selected, gems) + analyzers.flat_map(&:warnings) +
                  gem_metadata_resolver.warnings + http.failure_messages
      )
    ensure
      http.close
    end

    # Tells what keeps the gem from being reported as unused. Returns nil if it is neither installed nor used.
    def explain(gem_name)
      gemfile_parser.expose_bundle
      @config = config.ignoring(gemfile_parser.ignored_analyzers)
      gems = gemfile_parser.parse
      gem_entry = (gems + gemfile_parser.dependency_entries(gems)).find { |entry| entry.name == gem_name }
      return if gem_entry.nil? && gem_name == "bundler"

      # A gem that is not in the bundle can be a private one, so RubyGems.org does not get its name.
      missing_gem = gem_name unless gem_entry
      gem_metadata_resolver([*missing_gem])
      finder = UsageFinder.new(missing_gem: missing_gem, **dependencies_of_analyzers)
      explanation = finder.explain(gem_entry || GemEntry.new(name: gem_name), gems)
      explanation.in_bundle = !gem_entry.nil?
      return unless explanation.in_bundle || explanation.usages.any?

      explanation.warnings = config.warnings + gemfile_parser.warnings + gem_metadata_resolver.warnings + http.failure_messages
      explanation
    ensure
      http.close
    end

    def installed_gems
      gemfile_parser.parse.map(&:name) | gemfile_parser.locked_versions.keys
    end

    # For code or versions that are not those of the Gemfile, such as earlier ones.
    def found_by(type, gemfile_parser, gems)
      @gemfile_parser = gemfile_parser
      build_analyzers([type]).first.analyze(gems)
    ensure
      http.close
    end

    private

    attr_reader :config, :gemfile_parser, :http

    def lockfile_warnings(selected, gems)
      skipped = selected & NEED_LOCKFILE
      problem = gemfile_parser.lockfile_problem(gems)
      return [] if skipped.empty? || problem.nil?

      ["#{problem}, so #{skipped.join(' and ')} could not check anything"]
    end

    def gem_metadata_resolver(unknown = [])
      removed = config.removed_gems.to_a.reject { |gem_entry| gemfile_parser.from_rubygems_org?(gem_entry) }
      @gem_metadata_resolver ||= GemMetadataResolver.new(
        unpublished: gemfile_parser.unpublished_gems + removed.map(&:name) + unknown, github_revisions: gemfile_parser.github_revisions, http: http
      )
    end

    def build_analyzers(selected)
      if selected.intersect?(%i[unused redundant missing])
        code_snapshot = CodeScanner.new(config, gem_names: (gemfile_parser.parse + gemfile_parser.runtime_dependencies).map(&:name)).scan
      end
      shared = dependencies_of_analyzers
      selected.map { |type| ANALYZERS.fetch(type).new(code_snapshot: code_snapshot, **shared) }
    end

    def dependencies_of_analyzers
      {
        config: config,
        gemfile_parser: gemfile_parser,
        dependency_resolver: DependencyResolver.new(gemfile_parser.dependency_tree),
        stdgems_client: StdgemsClient.new,
        rails_knowledge: RailsKnowledge.new,
        gem_metadata_resolver: gem_metadata_resolver,
        http: http
      }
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
