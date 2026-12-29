# frozen_string_literal: true

module GemXray
  module Analyzers
    class RedundantAnalyzer < Base
      def analyze(gems)
        # The Gemfile brings them in with "gemspec".
        @own_gems = gemfile_parser.own_gems
        gems.filter_map do |gem_entry|
          next if skipped?(gem_entry) || gemfile_parser.sets_source?(gem_entry) || gem_entry.options[:force_ruby_platform]
          # There is no entry to remove.
          next if gem_entry.options[:only_in_gemspec]

          roots = @own_gems + gems.select { |parent| installed_with?(parent, gem_entry) }.map(&:name)
          path = dependency_resolver.find_parent(target: gem_entry.name, roots: roots, max_depth: config.redundant_depth)
          redundant_result(gem_entry, path[:gems], roots) if path && compatible_dependency?(gem_entry, path[:edges].last)
        end
      end

      private

      def redundant_result(gem_entry, chain, roots)
        intention = intention_of(gem_entry, declared: declared_in_gemspec?(chain))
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

      # A project that uses a gem should list it, but once is enough.
      def intention_of(gem_entry, declared:)
        return "version is pinned in Gemfile (#{gem_entry.version})" if gem_entry.pinned_version?
        return "the Gemfile can ask for another version" if gem_entry.version_varies?

        # Extensions such as "active_support/all" leave no trace in the code that uses them.
        loaded = Array(gem_entry.autorequire).grep(String) - [gem_entry.name, gem_entry.name.tr("-", "/")]
        return "Bundler.require loads #{loaded.join(' and ')} because of the entry" if loaded.any?

        "your project uses it directly" if !declared && code_snapshot && used_directly?(gem_entry)
      end

      def detail_for(gem_entry, chain, roots)
        if declared_in_gemspec?(chain)
          detail = "the gemspec of #{chain.first} already declares it"
          return needs_require?(gem_entry) ? "#{detail}; your code uses it without a require, so add one if you remove the entry" : detail
        end

        detail = "already installed as a dependency of #{chain.first}"
        detail = "#{detail} (#{chain.join(' -> ')})" if chain.length > 2
        return detail unless relies_on_auto_require?(gem_entry, chain[-2], roots - @own_gems)

        "#{detail}; #{chain[-2]} does not seem to load it, so add a require if you remove the entry"
      end

      # Bundler.require only loads gems that the Gemfile lists itself.
      def relies_on_auto_require?(gem_entry, parent_name, roots)
        needs_require?(gem_entry) && !loaded_by?(parent_name, gem_entry, roots)
      end

      def needs_require?(gem_entry)
        require_candidates(gem_entry).any? && !required?(gem_entry) && constants_used?(gem_entry)
      end

      def declared_in_gemspec?(chain)
        chain.length == 2 && @own_gems.include?(chain.first)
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

      # A parent in :test does not provide the gem when only the default group is installed. The same goes for platforms.
      def installed_with?(parent, gem_entry)
        return false if parent.name == gem_entry.name || parent.options[:left_out]

        within?(gem_entry.groups, parent.groups) && within?(Array(gem_entry.options[:platforms]), Array(parent.options[:platforms]))
      end

      # An empty list means no restriction.
      def within?(items, others)
        others.empty? || (items.any? && (items - others).empty?)
      end

      def compatible_dependency?(gem_entry, edge)
        return true unless gem_entry.pinned_version?

        pinned_requirement = Gem::Requirement.new(gem_entry.version.split(","))
        resolved_version = gemfile_parser.resolved_version(gem_entry.name)
        !resolved_version.nil? && pinned_requirement.satisfied_by?(resolved_version) && edge.requirement.satisfied_by?(resolved_version)
      end
    end
  end
end
