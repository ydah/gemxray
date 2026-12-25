# frozen_string_literal: true

module GemXray
  module Analyzers
    class RedundantAnalyzer < Base
      def analyze(gems)
        gems.filter_map do |gem_entry|
          next if skipped?(gem_entry) || gemfile_parser.sets_source?(gem_entry)

          roots = gems.select { |parent| installed_with?(parent, gem_entry) }.map(&:name)
          path = dependency_resolver.find_parent(target: gem_entry.name, roots: roots, max_depth: config.redundant_depth)
          redundant_result(gem_entry, path[:gems], roots) if path && compatible_dependency?(gem_entry, path[:edges].last)
        end
      end

      private

      def redundant_result(gem_entry, chain, roots)
        intention = intention_of(gem_entry)
        result = build_result(
          gem_entry: gem_entry,
          type: :redundant,
          severity: intention ? :info : :warning,
          detail: detail_for(gem_entry, chain, roots),
          provided_by: chain.first
        )
        return result unless intention

        result.add_reason(type: :redundant, severity: :info, detail: "#{intention}, so this may be intentional")
      end

      def intention_of(gem_entry)
        return "version is pinned in Gemfile (#{gem_entry.version})" if gem_entry.pinned_version?

        "your code uses it directly" if required?(gem_entry) || constants_used?(gem_entry)
      end

      def detail_for(gem_entry, chain, roots)
        detail = "already installed as a dependency of #{chain.first}"
        detail = "#{detail} (#{chain.join(' -> ')})" if chain.length > 2
        return detail unless relies_on_auto_require?(gem_entry, chain[-2], roots)

        "#{detail}; #{chain[-2]} does not seem to load it, so add a require if you remove the entry"
      end

      # Bundler.require only loads gems that the Gemfile lists itself.
      def relies_on_auto_require?(gem_entry, parent_name, roots)
        return false if require_candidates(gem_entry).empty? || required?(gem_entry)

        constants_used?(gem_entry) && !loaded_by?(parent_name, gem_entry, roots)
      end

      def required?(gem_entry)
        code_snapshot&.require_used?(require_candidates(gem_entry))
      end

      def constants_used?(gem_entry)
        code_snapshot&.constant_used?(
          gem_metadata_resolver.constant_candidates_for(gem_entry.name, version_requirement: metadata_version(gem_entry))
        )
      end

      def loaded_by?(parent_name, gem_entry, roots)
        features = features_of(gem_entry)
        siblings = dependency_resolver.dependencies_of(parent_name) - [gem_entry.name]
        other_parents = roots.select { |root| dependency_resolver.dependencies_of(root).include?(gem_entry.name) }
        # Without the source of the parent there is nothing to warn about.
        [parent_name, *siblings, *other_parents].any? do |name|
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
