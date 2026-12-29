# frozen_string_literal: true

module GemXray
  module Analyzers
    class VersionAnalyzer < Base
      BEFORE_UPGRADE = "you can update it before the upgrade"
      OTHER_RUBIES = /\A(?:jruby|rbx|truffleruby)/.freeze

      def analyze(gems)
        ruby_version = gemfile_parser.ruby_version
        rails_version = gemfile_parser.rails_version(gems)
        default_gems = stdgems_client.lasting_default_gems_for(ruby_version)

        unnecessary = gems.each_with_object([]) do |gem_entry, results|
          next if skipped?(gem_entry) || only_for_other_rubies?(gem_entry)

          if default_gems.include?(gem_entry.name) && !gem_entry.pinned_version? && !gem_entry.version_varies? && !gemfile_parser.sets_source?(gem_entry)
            results << build_result(
              gem_entry: gem_entry,
              type: :version_redundant,
              severity: :warning,
              detail: "Ruby #{ruby_version} already includes this"
            )
          end

          change = rails_knowledge.find_removal(gem_entry.name, rails_version)
          next if change.nil? || (change.dependency_of_rails && (gem_entry.pinned_version? || gem_entry.version_varies?))

          results << build_result(
            gem_entry: gem_entry,
            type: :version_redundant,
            severity: :warning,
            detail: "since Rails #{change.since}, #{change.reason}"
          )
        end
        config.ruby_version || config.rails_version ? unnecessary + blocking_upgrade(gems, unnecessary.map(&:gem_name)) : unnecessary
      end

      private

      # Gems whose locked version does not allow the version of Ruby or Rails that the user asks about.
      def blocking_upgrade(gems, unnecessary)
        if (problem = gemfile_parser.lockfile_problem(gems))
          warnings << "#{problem}, so gemxray could not check which gems allow #{asked}"
          return []
        end

        locked = gemfile_parser.locked_versions
        rails_gems = UpgradeLimits::RAILS_GEMS & locked.keys
        limits = UpgradeLimits.new(http: http, ruby: config.ruby_version, rails: config.rails_version, rails_gems: rails_gems)
        warnings << "RubyGems.org has no Rails #{config.rails_version}, so only the limits that gems declare in advance are known" if config.rails_version && limits.unknown_rails?
        # The other parser returns the versions that the user asks about.
        project = GemfileParser.new(gemfile_parser.gemfile_path, lockfile_path: gemfile_parser.lockfile_path)
        platforms = gemfile_parser.locked_platforms
        declared = gems.to_h { |gem_entry| [gem_entry.name, gem_entry] }
        project_rails = locked.values_at(*UpgradeLimits::RAILS_GEMS).compact.first&.to_s
        current = UpgradeLimits.new(http: http, ruby: project.ruby_version, rails: project_rails, rails_gems: rails_gems)
        # What Ruby needs has to work with the Rails that the project keeps.
        wanted = config.rails_version ? limits : UpgradeLimits.new(http: http, ruby: config.ruby_version, rails: project_rails, rails_gems: rails_gems)
        tree = gemfile_parser.dependency_tree
        # One finding is enough for all gems that change together with Rails.
        locked = locked.except(*UpgradeLimits::RAILS_GEMS - ["rails"]) if locked.key?("rails")
        limits_of_rails(limits, locked, declared, gems) + concurrent_filter_map(locked.to_a) do |name, version|
          gem_entry = declared.fetch(name) { GemEntry.new(name: name, version: version.to_s) }
          next if skipped?(gem_entry)

          published = gemfile_parser.from_rubygems_org?(gem_entry)
          found = limits.limits_of(name, version, tree.fetch(name, []).map { |edge| with_override(edge) }, platforms.fetch(name), published: published, ruby_override: gemfile_parser.ruby_override(name))
          next if found.empty?

          fix = UpgradeLimits::Fix.new(gemfile_parser.local?(gem_entry) ? :local : :unknown)
          fix = fix_for(name, version, platforms.fetch(name), found, wanted, limits) if published
          # Without the entry, the gem is gone, unless another gem requires it.
          fix = UpgradeLimits::Fix.new(:unnecessary) if fix.kind == :none && unnecessary.include?(name) && tree.values.flatten.none? { |edge| edge.name == name }
          order = order_of(name, fix, platforms.fetch(name), current)
          blocked_result(gem_entry, version, found, fix, [order, *(unmet_needs(gem_entry, fix.version, gems, UpgradeLimits::RAILS_GEMS) if newer?(fix.version, gem_entry))], gems)
        end
      end

      def order_of(name, fix, platforms, current)
        return unless fix.kind == :update

        current.allows?(name, fix.version, platforms) ? BEFORE_UPGRADE : "update it as part of the upgrade, because it rules out your current Ruby or Rails"
      end

      def asked
        [("Ruby #{config.ruby_version}" if config.ruby_version), ("Rails #{config.rails_version}" if config.rails_version)].compact.join(" and ")
      end

      def fix_for(name, version, platforms, found, wanted, limits)
        fix, other = [wanted, limits].map { |choice| choice.fix_for(name, version, platforms, gemfile_parser.ruby_version, older: found.all?(&:too_old)) }
        # "It allows Ruby 3.3, but requires Ruby 3.4" helps nobody.
        fix = UpgradeLimits::Fix.new(:none) if fix.kind == :newer_ruby && found.any? { |limit| limit.target.start_with?("Ruby") }
        fix.kind == :none && other.kind == :update ? UpgradeLimits::Fix.new(:newer_rails, other.version) : fix
      end

      def with_override(edge)
        GemfileParser::DependencyEdge.new(name: edge.name, requirement: overridden(edge.name, { edge.name => edge.requirement }).values.first)
      end

      # What the new version of Rails itself needs.
      def limits_of_rails(limits, locked, declared, gems)
        names = UpgradeLimits::RAILS_GEMS & gemfile_parser.locked_versions.keys
        name = names.find { |gem_name| declared.key?(gem_name) } || names.first
        gem_entry = declared.fetch(name) { GemEntry.new(name: name) }
        return [] if name.nil? || config.rails_version.nil? || skipped?(gem_entry)

        required = limits.ruby_for_rails(gemfile_parser.ruby_version)
        ruby = ["Rails #{config.rails_version} requires Ruby #{required}, which rules out Ruby #{gemfile_parser.ruby_version}", "Update Ruby before Rails"] if required
        target = limits.newest_rails
        found = target && target > Gem::Version.new(locked[name]) ? names.map { |gem_name| obstacles_to(gem_name, target, gems, UpgradeLimits::RAILS_GEMS, depth: 1) }.reduce(:merge) : {}
        others = obstacles_text(found).values.map do |text|
          # Earlier versions of the series may do without that, and Bundler would take one of those.
          ["Rails #{target} needs #{text}", "#{text.end_with?('in the Gemfile, too') ? 'Add that limit to' : 'Change that limit in'} the Gemfile as part of the upgrade"]
        end
        [ruby, *others].compact.map do |detail, suggestion|
          build_result(gem_entry: gem_entry, type: :upgrade_blocked, severity: :warning, detail: detail, suggestion: suggestion)
        end
      end

      def blocked_result(gem_entry, version, limits, fix, notes, gems)
        targets = limits.map(&:target).join(" and ")
        name = gem_entry.name
        suggestion =
          case fix.kind
          when :local then "Allow #{targets} in the gemspec of #{name}, which is in a local directory"
          when :newer_ruby then "#{name} #{fix.version} allows #{targets}, but requires Ruby #{fix.needed_ruby}, so update Ruby first"
          when :unknown then "Check whether a newer version of #{name} allows #{targets}"
          when :none then "No newer version of #{name} allows #{asked}, so ask its maintainers or look for a replacement"
          when :source then "No build of #{name} allows #{targets} yet, so wait for one, or compile #{fix.version}, the newest version, with `bundle lock --add-platform ruby`"
          when :newest_source then "No build of #{name} allows #{targets}, so compile #{fix.version}, the newest version, with `bundle lock --add-platform ruby`"
          when :windows
            "Run `bundle lock --add-platform #{UpgradeLimits::WINDOWS.last}`, because Ruby 3.1 and later need other builds on Windows#{", and update #{name} to #{fix.version}" if fix.version > Gem::Version.new(version)}"
          when :newer_rails then "#{name} #{fix.version} allows #{targets}, but not your version of Rails, so update Rails as well"
          when :unnecessary then "No newer version of #{name} allows #{asked}, so remove it as part of the upgrade"
          when :older then "Only older versions of #{name} allow #{targets}, and #{fix.version} is the newest of them"
          else "Update #{name} to #{fix.version}, the lowest version that allows #{targets}"
          end
        notes = [*notes, limits_text(limits_below(fix.version, gem_entry, gems))].compact
        command = ": bundle update --conservative #{name}" if notes == [BEFORE_UPGRADE]
        suggestion = "#{[suggestion, *notes].join('; ')}#{command}"
        first, *rest = limits.map { |limit| "#{name} #{version} requires #{limit.requirement}, which rules out #{limit.target}" }
        result = build_result(gem_entry: gem_entry, type: :upgrade_blocked, severity: :warning, detail: first, suggestion: suggestion)
        rest.each { |detail| result.add_reason(type: :upgrade_blocked, severity: :warning, detail: detail) }
        with_path(result, gem_entry, gems)
      end

      # What else has to change for the suggested version. The gems of Rails change anyway.
      def limits_below(version, gem_entry, gems)
        return {} unless newer?(version, gem_entry)

        lasting(requirements_on(gem_entry.name, gems).except(*UpgradeLimits::RAILS_GEMS), [gem_entry.name], [version], gems)
      end

      def newer?(version, gem_entry)
        version && version > Gem::Version.new(gemfile_parser.resolved_version(gem_entry.name))
      end

      def only_for_other_rubies?(gem_entry)
        platforms = Array(gem_entry.options[:platforms])
        platforms.any? && platforms.all?(OTHER_RUBIES)
      end
    end
  end
end
