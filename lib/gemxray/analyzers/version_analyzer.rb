# frozen_string_literal: true

module GemXray
  module Analyzers
    class VersionAnalyzer < Base
      OTHER_RUBIES = /\A(?:jruby|rbx|truffleruby)/.freeze

      def analyze(gems)
        ruby_version = gemfile_parser.ruby_version
        rails_version = gemfile_parser.rails_version(gems)
        default_gems = stdgems_client.lasting_default_gems_for(ruby_version)

        unnecessary = gems.each_with_object([]) do |gem_entry, results|
          next if skipped?(gem_entry) || only_for_other_rubies?(gem_entry)

          if default_gems.include?(gem_entry.name) && !gem_entry.pinned_version? && !gemfile_parser.sets_source?(gem_entry)
            results << build_result(
              gem_entry: gem_entry,
              type: :version_redundant,
              severity: :warning,
              detail: "Ruby #{ruby_version} already ships this as a default gem"
            )
          end

          change = rails_knowledge.find_removal(gem_entry.name, rails_version)
          next if change.nil? || (change.dependency_of_rails && gem_entry.pinned_version?)

          results << build_result(
            gem_entry: gem_entry,
            type: :version_redundant,
            severity: :warning,
            detail: "since Rails #{change.since}, #{change.reason}"
          )
        end
        config.ruby_version || config.rails_version ? unnecessary + blocking_upgrade(gems) : unnecessary
      end

      private

      # Gems whose locked version does not allow the version of Ruby or Rails that the user asks about.
      def blocking_upgrade(gems)
        asked = [("Ruby #{config.ruby_version}" if config.ruby_version), ("Rails #{config.rails_version}" if config.rails_version)].compact.join(" and ")
        if (problem = gemfile_parser.lockfile_problem(gems))
          warnings << "#{problem}, so gemxray could not check which gems allow #{asked}"
          return []
        end

        limits = UpgradeLimits.new(http: http, ruby: config.ruby_version, rails: config.rails_version)
        warnings << "RubyGems.org has no Rails #{config.rails_version}, so only the limits that gems declare in advance are known" if config.rails_version && limits.unknown_rails?
        # The other parser returns the versions that the user asks about.
        project = GemfileParser.new(gemfile_parser.gemfile_path, lockfile_path: gemfile_parser.lockfile_path)
        current = UpgradeLimits.new(http: http, ruby: project.ruby_version, rails: project.rails_version)
        tree = gemfile_parser.dependency_tree
        platforms = gemfile_parser.locked_platforms
        declared = gems.to_h { |gem_entry| [gem_entry.name, gem_entry] }
        locked = gemfile_parser.locked_versions
        # One finding is enough for all gems that change together with Rails.
        locked = locked.except(*UpgradeLimits::RAILS_GEMS - ["rails"]) if locked.key?("rails")
        [rails_without_ruby(limits, locked, declared)].compact + concurrent_filter_map(locked.to_a) do |name, version|
          gem_entry = declared.fetch(name) { GemEntry.new(name: name, version: version.to_s) }
          next if skipped?(gem_entry)

          published = gemfile_parser.from_rubygems_org?(gem_entry)
          found = limits.limits_of(name, version, tree.fetch(name, []), platforms.fetch(name), published: published)
          next if found.empty?

          fix = UpgradeLimits::Fix.new(gemfile_parser.local?(gem_entry) ? :local : :unknown)
          fix = limits.fix_for(name, version, platforms.fetch(name), gemfile_parser.ruby_version, older: found.all?(&:too_old)) if published
          if fix.kind == :update
            order = current.allows?(name, fix.version, platforms.fetch(name)) ? "you can update it before the upgrade" : "update it as part of the upgrade, because it rules out your current Ruby or Rails"
          end
          blocked_result(gem_entry, version, found, fix, order, gems)
        end
      end

      def rails_without_ruby(limits, locked, declared)
        name = %w[rails railties].find { |gem_name| locked.key?(gem_name) }
        required = limits.ruby_for_rails(gemfile_parser.ruby_version) if name && config.rails_version
        gem_entry = declared.fetch(name) { GemEntry.new(name: name) }
        return if required.nil? || skipped?(gem_entry)

        build_result(
          gem_entry: gem_entry, type: :upgrade_blocked, severity: :warning,
          detail: "Rails #{config.rails_version} requires Ruby #{required}, which rules out Ruby #{gemfile_parser.ruby_version}",
          suggestion: "Update Ruby before Rails"
        )
      end

      def blocked_result(gem_entry, version, limits, fix, order, gems)
        targets = limits.map(&:target).join(" and ")
        name = gem_entry.name
        suggestion =
          case fix.kind
          when :local then "Allow #{targets} in the gemspec of #{name}, which is in a local directory"
          when :newer_ruby then "#{name} #{fix.version} allows #{targets}, but requires Ruby #{fix.needed_ruby}, so update Ruby first"
          when :unknown then "Check whether a newer version of #{name} allows #{targets}"
          when :none then "No newer version of #{name} allows #{targets}, so ask its maintainers or look for a replacement"
          when :source then "No build of #{name} allows #{targets} yet, so wait for one, or compile #{fix.version}, the newest version, with `bundle lock --add-platform ruby`"
          when :older then "Only older versions of #{name} allow #{targets}, and #{fix.version} is the newest of them"
          else "Update #{name} to #{fix.version}, the lowest version that allows #{targets}"
          end
        suggestion = [suggestion, order, limits_text(limits_below(fix.version, gem_entry, gems))].compact.join("; ")
        first, *rest = limits.map { |limit| "#{name} #{version} requires #{limit.requirement}, which rules out #{limit.target}" }
        result = build_result(gem_entry: gem_entry, type: :upgrade_blocked, severity: :warning, detail: first, suggestion: suggestion)
        rest.each { |detail| result.add_reason(type: :upgrade_blocked, severity: :warning, detail: detail) }
        with_path(result, gem_entry, gems)
      end

      # What else has to change for the suggested version. The gems of Rails change anyway.
      def limits_below(version, gem_entry, gems)
        return {} unless version && version > Gem::Version.new(gemfile_parser.resolved_version(gem_entry.name))

        requirements_on(gem_entry.name, gems).except(*UpgradeLimits::RAILS_GEMS).reject { |_source, requirement| requirement.satisfied_by?(version) }
      end

      def only_for_other_rubies?(gem_entry)
        platforms = Array(gem_entry.options[:platforms])
        platforms.any? && platforms.all?(OTHER_RUBIES)
      end
    end
  end
end
