# frozen_string_literal: true

module GemXray
  module Analyzers
    class RedundantAnalyzer < Base
      def analyze(gems)
        gems.filter_map do |gem_entry|
          next if skipped?(gem_entry)

          path = dependency_resolver.find_parent(
            target: gem_entry.name,
            roots: gems.select { |parent| installed_with?(parent, gem_entry) }.map(&:name),
            max_depth: config.redundant_depth
          )
          next unless path
          next unless compatible_dependency?(gem_entry, path[:edges].last)

          detail = "already installed as a dependency of #{path[:gems].first}"
          detail = "#{detail} (#{path[:gems].join(' -> ')})" if path[:gems].length > 2
          if relies_on_auto_require?(gem_entry, path[:gems][-2])
            detail = "#{detail}; #{path[:gems][-2]} does not seem to load it, so add a require if you remove the entry"
          end

          result = build_result(
            gem_entry: gem_entry,
            type: :redundant,
            severity: gem_entry.pinned_version? ? :info : :warning,
            detail: detail,
            provided_by: path[:gems].first
          )

          if gem_entry.pinned_version?
            result.add_reason(
              type: :redundant,
              severity: :info,
              detail: "version is pinned in Gemfile (#{gem_entry.version}), so this may be intentional"
            )
          end

          result
        end
      end

      private

      # Bundler.require only loads gems that the Gemfile lists itself.
      def relies_on_auto_require?(gem_entry, parent_name)
        candidates = require_candidates(gem_entry)
        return false if code_snapshot.nil? || candidates.empty? || code_snapshot.require_used?(candidates)

        version = metadata_version(gem_entry)
        constants = gem_metadata_resolver.constant_candidates_for(gem_entry.name, version_requirement: version)
        code_snapshot.constant_used?(constants) && !loaded_by?(parent_name, gem_entry, version)
      end

      def loaded_by?(parent_name, gem_entry, version)
        features = require_candidates(gem_entry) +
                   gem_metadata_resolver.require_paths_for(gem_entry.name, version_requirement: version)
        siblings = gemfile_parser.dependency_tree.fetch(parent_name, []).map(&:name) - [gem_entry.name]
        # Without the source of the parent there is nothing to warn about.
        [parent_name, *siblings].any? do |name|
          loaded = gem_metadata_resolver.requires_of(name, version_requirement: gemfile_parser.resolved_version(name)&.to_s)
          loaded.nil? ? name == parent_name : loaded.intersect?(features)
        end
      end

      # A parent in :test does not provide the gem when only the default group is installed.
      def installed_with?(parent, gem_entry)
        return false if parent.name == gem_entry.name
        return true if parent.groups.empty?

        gem_entry.groups.any? && (gem_entry.groups - parent.groups).empty?
      end

      def compatible_dependency?(gem_entry, edge)
        return true unless gem_entry.pinned_version?

        requirement = edge.requirement
        return true unless requirement

        pinned_requirement = Gem::Requirement.new(gem_entry.version.split(","))
        resolved_version = gemfile_parser.resolved_version(gem_entry.name)
        if resolved_version
          return pinned_requirement.satisfied_by?(resolved_version) && requirement.satisfied_by?(resolved_version)
        end

        allowed_versions = sample_versions_for(gem_entry.version)

        allowed_versions.any? do |version|
          pinned_requirement.satisfied_by?(version) && requirement.satisfied_by?(version)
        end
      rescue ArgumentError
        false
      end

      def sample_versions_for(requirement_string)
        versions = requirement_string.scan(/\d+(?:\.\d+)+/).map { |value| Gem::Version.new(value) }
        versions << Gem::Version.new(requirement_string[/\d+(?:\.\d+)+/] || "0")
        versions.uniq
      end
    end
  end
end
