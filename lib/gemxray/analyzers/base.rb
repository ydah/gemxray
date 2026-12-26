# frozen_string_literal: true

module GemXray
  module Analyzers
    class Base
      include Concurrent

      AUTOLOADED_GEMS = %w[
        bootsnap devise sidekiq sidekiq-cron delayed_job_active_record good_job
        letter_opener_web rack-mini-profiler spring sprockets-rails turbo-rails
        stimulus-rails importmap-rails propshaft web-console solid_queue
        solid_cache solid_cable tzinfo-data
      ].freeze
      MAX_LISTED_LIMITS = 3

      # Reasons why the results may be incomplete.
      attr_reader :warnings

      def initialize(config:, gemfile_parser:, code_snapshot: nil, dependency_resolver: nil, stdgems_client: nil,
                     rails_knowledge: nil, gem_metadata_resolver: GemMetadataResolver.new, http: HttpClient.new)
        @config = config
        @gemfile_parser = gemfile_parser
        @code_snapshot = code_snapshot
        @dependency_resolver = dependency_resolver
        @stdgems_client = stdgems_client
        @rails_knowledge = rails_knowledge
        @gem_metadata_resolver = gem_metadata_resolver
        @http = http
        @warnings = []
      end

      private

      attr_reader :config, :gemfile_parser, :code_snapshot, :dependency_resolver, :stdgems_client, :rails_knowledge,
                  :gem_metadata_resolver, :http

      def skipped?(gem_entry)
        config.whitelisted?(gem_entry.name) || config.ignore_gem?(gem_entry.name)
      end

      # Gem metadata may require downloading the package, so it is consulted last.
      def used_directly?(gem_entry)
        code_snapshot.require_used?(require_candidates(gem_entry)) ||
          code_snapshot.mentioned?(gem_entry.name) ||
          code_snapshot.called?(gem_entry.name) ||
          used_through_package?(gem_entry.name, metadata_version(gem_entry))
      end

      def used_through_package?(gem_name, version)
        constants = gem_metadata_resolver.constant_candidates_for(gem_name, version_requirement: version)
        executables = gem_metadata_resolver.executables_for(gem_name, version_requirement: version)
        methods = gem_metadata_resolver.characteristic_methods_for(gem_name, version_requirement: version)
        # Validators are found by their own name, whichever module they are in.
        validators = constants.filter_map { |name| name[/::(\w+Validator)\z/, 1] }
        code_snapshot.constant_used?(constants + validators) ||
          code_snapshot.method_names.intersect?(methods.to_set) ||
          code_snapshot.matchers.intersect?(gem_metadata_resolver.methods_of(gem_name, version_requirement: version).to_set) ||
          executables.any? { |name| code_snapshot.mentioned?(name) } ||
          code_snapshot.requires.intersect?(
            gem_metadata_resolver.require_paths_for(gem_name, version_requirement: version).to_set
          )
      end

      # Gems can add to constants of others, such as TZInfo in icalendar. Their own have the name of the gem or hold most of its code.
      def main_constants_of(gem_entry)
        constants = gem_metadata_resolver.constant_candidates_for(gem_entry.name, version_requirement: metadata_version(gem_entry))
        namespaces = constants.group_by { |name| name[/\A\w+/].downcase }
        largest = namespaces.max_by { |_name, members| members.length }&.first
        name = gem_entry.name.downcase.delete("-_")
        namespaces.select { |namespace, _members| namespace == largest || name.start_with?(namespace) }.values.flatten
      end

      def default_gems
        stdgems_client ? stdgems_client.default_gems_for(gemfile_parser.ruby_version) : []
      end

      # Tells which entry of the Gemfile brings in a gem that is only installed as a dependency.
      def with_path(result, gem_entry, gems)
        path = path_to(gem_entry, gems)
        return result unless path

        reason = result.reasons.first
        result.add_reason(type: reason.type, severity: reason.severity, detail: "installed through #{path.join(' -> ')}")
      end

      # Entries outside development and test come first, because they show that production is affected.
      def path_to(gem_entry, gems)
        return if gem_entry.line_number || dependency_resolver.nil? || gems.any? { |direct| direct.name == gem_entry.name }

        [gems.reject(&:development_group?), gems].each do |entries|
          path = dependency_resolver.find_parent(target: gem_entry.name, roots: entries.map(&:name), max_depth: Float::INFINITY)
          return path[:gems] if path
        end
        nil
      end

      # What the Gemfile and the locked gems allow, starting with direct entries.
      def requirements_on(gem_name, gems)
        declared = gems.select { |entry| entry.name == gem_name && entry.version }
                       .to_h { |entry| ["the Gemfile", Gem::Requirement.new(entry.version.split(","))] }
        parents = dependency_resolver&.requirements_on(gem_name) || {}
        overridden(gem_name, declared.merge(parents.slice(*gems.map(&:name)), parents))
      end

      # A version in "override" replaces all requirements. Other values, such as :ignore_upper, change each of them.
      def overridden(gem_name, requirements)
        override = gemfile_parser.version_override(gem_name)
        return requirements unless override
        return { "the override in the Gemfile" => override.apply_to(nil) } if override.operation.is_a?(String)

        requirements.transform_values { |requirement| override.apply_to(requirement) }
      end

      def limits_text(limits)
        return if limits.empty?

        listed = limits.first(MAX_LISTED_LIMITS).map { |source, requirement| "#{source} (#{requirement})" }
        listed << "#{limits.length - listed.length} more" if limits.length > listed.length
        "what requires an older version has to change too: #{listed.join(', ')}"
      end

      # Bundler updates what a new version needs on its own, but not if something else rules that out, and it takes no step back.
      # "it also needs ransack >= 4.0, but the Gemfile requires ~> 2.6"
      def unmet_needs(gem_entry, version, gems, changing_anyway = [])
        index = UpgradeLimits.new(http: http)
        index.needs_of(gem_entry.name, version).except(*changing_anyway).filter_map do |name, needed|
          locked = gemfile_parser.resolved_version(name)
          next if locked.nil? || needed.satisfied_by?(Gem::Version.new(locked))

          versions = index.versions_meeting(name, needed)
          text = "it also needs #{name} #{needed.as_list.grep_v(/!=/).sort.reverse.join(', ')}"
          others = requirements_on(name, gems).except(gem_entry.name).reject { |_source, requirement| versions.any? { |item| requirement.satisfied_by?(item) } }
          if versions.any? && others.any?
            "#{text}, but #{others.first(MAX_LISTED_LIMITS).map { |source, requirement| "#{source} requires #{requirement}" }.join(" and ")}"
          elsif versions.any? && versions.max < Gem::Version.new(locked)
            "#{text}, but #{locked} is locked, so limit #{name} in the Gemfile, too"
          end
        end
      end

      def exact_version(value)
        operator, version = Gem::Requirement.new(value.to_s).requirements.first
        version if operator == "="
      rescue Gem::Requirement::BadRequirementError
        nil
      end

      def resolved_version_for(gem_entry)
        gemfile_parser.resolved_version(gem_entry.name) || exact_version(gem_entry.version)
      end

      def build_result(gem_entry:, type:, severity:, detail:, cvss: nil, **attributes)
        Result.new(
          gem_name: gem_entry.name,
          gemfile_line: gem_entry.line_number,
          gemfile_end_line: gem_entry.end_line,
          gemfile_path: gem_entry.gemfile_path,
          untaken_lines: gem_entry.untaken_lines,
          gemfile_group: gem_entry.gemfile_group,
          reasons: [Result::Reason.new(type: type, detail: detail, severity: severity, cvss: cvss)],
          severity: severity,
          **attributes
        )
      end

      def require_candidates(gem_entry)
        gem_entry.require_names.uniq
      end

      # Everything another gem may pass to +require+ to load this one, even when the Gemfile says require: false.
      def features_of(gem_entry)
        require_candidates(gem_entry) |
          gem_metadata_resolver.require_paths_for(gem_entry.name, version_requirement: metadata_version(gem_entry))
      end

      def metadata_version(gem_entry)
        (gemfile_parser.resolved_version(gem_entry.name) || gem_entry.version)&.to_s
      end

      def autoloaded_gem?(gem_entry)
        return true if AUTOLOADED_GEMS.include?(gem_entry.name)

        gem_metadata_resolver.railtie?(gem_entry.name, version_requirement: metadata_version(gem_entry))
      end
    end
  end
end
