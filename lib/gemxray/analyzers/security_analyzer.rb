# frozen_string_literal: true

module GemXray
  module Analyzers
    class SecurityAnalyzer < Base
      RAILS_GEMS = %w[rails railties actionpack activerecord activesupport].freeze

      def analyze(gems)
        vulnerabilities(gems) + unsupported_series(gems)
      end

      private

      def vulnerabilities(gems)
        fetcher = SecurityAdvisoryFetcher.new(
          advisory_db_path: config.security_advisory_db_path,
          cache_ttl: config.cache_ttl,
          http: http,
          warnings: warnings
        )
        locked_versions = gemfile_parser.locked_versions
        ignored = config.security_ignored_advisories
        warnings.concat(gemfile_parser.insecure_sources.map { |address| "#{address} is not encrypted, so gems from there can be replaced on the way" })
        if (problem = gemfile_parser.lockfile_problem(gems))
          warnings << "#{problem}, so only gems with an exact version in the Gemfile were checked for vulnerabilities"
        end
        warn_about_unlocked(gemfile_parser.missing_in_lockfile(gems))

        known_for = Hash.new do |all, name|
          all[name] = fetcher.fetch(name).reject { |advisory| advisory.identifiers.intersect?(ignored) || only_for_jruby?(advisory) }
        end
        hidden = []
        results = security_entries(gems, locked_versions).filter_map do |gem_entry|
          version = exact_version(gem_entry.version)
          next unless version

          known = known_for[gem_entry.name]
          advisories = known.select { |advisory| advisory.vulnerable?(version) }
          next if advisories.empty?

          if skipped?(gem_entry)
            hidden << gem_entry.name
            next
          end

          requirements = requirements_on_release(gem_entry.name, gems)
          fix, shared = best_fix(gem_entry, version, requirements, known_for, gems)
          build_security_result(gem_entry, version, advisories, suggestion_for(gem_entry, fix, requirements, version, known, gems, shared: shared))
            .then { |result| with_path(result, gem_entry, gems) }
        end
        rubies = vulnerable_rubies(fetcher, ignored, known_for.values.flatten, hidden)
        bundler = vulnerable_bundler(known_for, hidden)
        warn_about(hidden)
        [*results, *rubies, *bundler]
      rescue SecurityAdvisoryFetcher::UnavailableError => e
        warnings << e.message
        []
      end

      # The advisory database does not tell that nobody fixes a series any more.
      def unsupported_series(gems)
        rubies = gemfile_parser.named_rubies.flat_map do |version, files|
          files.map { |file| ["ruby", ruby_entry(version, File.expand_path(file, config.project_root))] }
        end
        rails = security_entries(gems, gemfile_parser.locked_versions).select { |entry| RAILS_GEMS.include?(entry.name) }
                                                                      .min_by { |entry| RAILS_GEMS.index(entry.name) }
        [*rubies, *([["rails", rails]] if rails)].filter_map do |product, gem_entry|
          version = product == "ruby" ? gem_entry.version : exact_version(gem_entry.version)
          status = end_of_life.status_of(product, version) unless skipped?(gem_entry)
          next if status.nil? || config.security_ignored_advisories.include?("#{product}-#{status.series}-eol".upcase)

          with_path(end_of_life_result(product, gem_entry, status), gem_entry, gems)
        end
      end

      def end_of_life_result(product, gem_entry, status)
        title = "#{product.capitalize} #{status.series}"
        detail = if status.date.nil?
                   "#{title} no longer receives security fixes"
                 elsif status.over
                   "#{title} has not received security fixes since #{status.date}"
                 else
                   "#{title} receives security fixes only until #{status.date}"
                 end
        build_result(
          gem_entry: gem_entry, type: :end_of_life, severity: status.over ? :warning : :info, detail: detail,
          suggestion: "Upgrade #{product.capitalize} to a series with longer support#{upgrade_help(product, status.supported)}"
        )
      end

      # An old gemxray may not know any series that is still supported.
      def upgrade_help(product, supported)
        return if supported.empty?

        ": #{supported.join(', ')}; to see which gems have to change first, run gemxray scan --only version --#{product} #{supported.first}"
      end

      def end_of_life
        @end_of_life ||= EndOfLife.new
      end

      # Ruby comes with gems such as "resolv". Bundler loads those of the lockfile instead, so their own version counts.
      def vulnerable_rubies(fetcher, ignored, checked, hidden)
        rubies = gemfile_parser.pinned_rubies
        return [] if rubies.empty?

        settled = ignored | checked.flat_map(&:identifiers)
        known = fetcher.fetch(SecurityAdvisoryFetcher::RUBY).reject { |advisory| advisory.identifiers.intersect?(settled) }
        rubies.filter_map do |version, files|
          advisories = known.select { |advisory| advisory.vulnerable?(version) }
          next if advisories.empty?

          entries = files.map { |file| ruby_entry(version, File.expand_path(file, config.project_root)) }
          if skipped?(entries.first)
            hidden << "ruby"
            next
          end

          fix = lowest_fix(version, known, [])
          advice = fix ? "to #{fix}, the lowest listed version without known vulnerabilities" : "as soon as a version without known vulnerabilities is listed"
          entries.map { |entry| build_security_result(entry, version, advisories, "Update Ruby in #{files.join(' and ')} #{advice}") }.reduce(:merge!)
        end
      end

      # Bundler installs the version that wrote the lockfile, and starts again with it.
      def vulnerable_bundler(known_for, hidden)
        version, line = gemfile_parser.locked_bundler
        advisories = version ? known_for["bundler"].select { |advisory| advisory.vulnerable?(version) } : []
        return if advisories.empty?

        entry = GemEntry.new(name: "bundler", version: version.to_s, gemfile_path: config.lockfile_path, line_number: line)
        if skipped?(entry)
          hidden << "bundler"
          return
        end

        fix = lowest_fix(version, known_for["bundler"], [])
        advice = "Update Bundler in #{File.basename(config.lockfile_path)}: bundle update --bundler"
        advice += " (#{fix} is the lowest listed version without known vulnerabilities)" if fix
        build_security_result(entry, version, advisories, advice)
      end

      def ruby_entry(version, path)
        GemEntry.new(name: "ruby", version: version, gemfile_path: path, line_number: gemfile_parser.ruby_line(path, version))
      end

      def only_for_jruby?(advisory)
        advisory.platform == "jruby" && !advisory.gem_name.start_with?("jruby") && !gemfile_parser.for_jruby?
      end

      # Whoever skips a gem because it looks unused may not expect that this hides its vulnerabilities, too.
      def warn_about(hidden)
        names = hidden.uniq.reject { |name| config.ignored_analyzers(name).include?(:security) }
        return if names.empty?

        warnings << "the settings skip gems with known vulnerabilities: #{names.join(', ')}; " \
                    "use overrides.<gem>.ignore: [unused] to skip only that check, or [security] to accept the vulnerabilities"
      end

      def warn_about_unlocked(gems)
        names = gems.reject { |gem_entry| skipped?(gem_entry) || config.ignored_analyzers(gem_entry.name).include?(:security) }.map(&:name).uniq
        return if names.empty?

        warnings << "#{File.basename(config.lockfile_path)} lacks gems of the Gemfile, so they were not checked for vulnerabilities: " \
                    "#{names.join(', ')}; run `bundle install#{GemXray.gemfile_option(config.gemfile_path)}` and scan again"
      end

      def security_entries(gems, locked_versions)
        return gems if locked_versions.empty?

        direct_entries = gems.each_with_object({}) { |gem_entry, index| index[gem_entry.name] = gem_entry }
        locked_versions.map do |name, version|
          direct_entry = direct_entries[name]
          direct_entry ? entry_with_locked_version(direct_entry, version) : GemEntry.new(name: name, version: version.to_s)
        end
      end

      def entry_with_locked_version(gem_entry, version)
        GemEntry.new(
          name: gem_entry.name,
          version: version.to_s,
          groups: gem_entry.groups,
          line_number: gem_entry.line_number,
          end_line: gem_entry.end_line,
          source_line: gem_entry.source_line,
          autorequire: gem_entry.autorequire,
          options: gem_entry.options,
          gemfile_path: gem_entry.gemfile_path
        )
      end

      # Also tells whether the gem itself has a lower fix, but not those that are released with it.
      def best_fix(gem_entry, version, requirements, known_for, gems)
        known = known_for[gem_entry.name]
        fix = lowest_fix(version, known, requirements.values)
        # Without a change to the Gemfile, Bundler takes the newest version anyway.
        unless fix && requirements.each_value.all? { |requirement| requirement.satisfied_by?(fix) }
          all_known = known + siblings_of(gem_entry.name, gemfile_parser.locked_versions).flat_map { |name| known_for[name] }
          common_fix = lowest_fix(version, all_known, requirements.values)
          return [final_release(gem_entry, common_fix, all_known), common_fix != fix] if common_fix
        end

        [final_release(gem_entry, easier_fix(gem_entry, version, requirements, known, gems, fix) || fix, known), false]
      end

      # Sidekiq 7 can be easier to reach than 6.5.10, which needs older versions of other gems.
      def easier_fix(gem_entry, version, requirements, known, gems, fix)
        return if fix.nil? || needs_for(gem_entry, fix, gems).empty?

        reachable_fixes(gem_entry, requirements, version, known, gems).reject { |item| known.any? { |advisory| advisory.vulnerable?(item) } }.min
      end

      # A version that fixes one advisory may be affected by another. Those that need no other change come first.
      def lowest_fix(version, advisories, requirements)
        candidates = advisories.flat_map(&:named_fixes).uniq.select { |fix| fix > Gem::Version.new(version) }
        candidates.sort_by { |fix| [requirements.count { |requirement| !requirement.satisfied_by?(fix) }.clamp(0, 1), fix.prerelease? ? 1 : 0, fix] }
                  .find { |fix| advisories.none? { |advisory| advisory.vulnerable?(fix) } }
      end

      # Advisories name the first fixed version, which may be a prerelease of a version that is out by now.
      def final_release(gem_entry, fix, advisories)
        return fix unless fix&.prerelease? && gemfile_parser.from_rubygems_org?(gem_entry)

        release = fix.release
        index = http.get("#{DeprecatedGemFetcher::COMPACT_INDEX}#{gem_entry.name}")
        published = index.success? && index.body.match?(/^#{Regexp.escape(release.to_s)}[ -]/)
        published && advisories.none? { |advisory| advisory.vulnerable?(release) } ? release : fix
      end

      def build_security_result(gem_entry, version, advisories, suggestion)
        first, *rest = advisories.sort_by.with_index { |advisory, index| [-(advisory.cvss || 0), index] }
        result = build_result(
          gem_entry: gem_entry,
          type: :security_vulnerability,
          severity: severity_of(first),
          detail: detail_for(gem_entry, version, first),
          suggestion: suggestion,
          cvss: first.cvss
        )

        rest.each do |advisory|
          result.add_reason(
            type: :security_vulnerability,
            severity: severity_of(advisory),
            detail: detail_for(gem_entry, version, advisory),
            cvss: advisory.cvss
          )
        end

        result
      end

      # Nothing is known about how serious a vulnerability without a score is.
      def severity_of(advisory)
        advisory.cvss && advisory.cvss < config.security_danger_cvss ? :warning : :danger
      end

      def detail_for(gem_entry, version, advisory)
        title = advisory.title.to_s.empty? ? "" : " (#{advisory.title})"
        score = ", #{advisory.cvss_text}" if advisory.cvss
        "#{gem_entry.name} #{version} is affected by #{advisory.identifier}#{title}#{score}; patched versions: #{advisory.patched_versions_text}"
      end

      # Only an entry of the Gemfile can be replaced.
      def replacement_for(gem_entry, gems)
        parent = path_to(gem_entry, gems)&.first
        "Consider replacing #{"#{parent}, which installs " if parent}#{gem_entry.name}, because no version of it without known vulnerabilities is listed"
      end

      # Leaves out what an update fixes.
      def acceptance_of(version, known)
        open = known.select { |advisory| advisory.vulnerable?(version) && advisory.named_fixes.empty? }.map(&:identifier)
        "to accept the risk, set security.ignore: [#{open.join(', ')}]" if open.any?
      end

      # +shared+ tells that the gem itself has a lower fix, but not those that are released with it.
      def suggestion_for(gem_entry, fix, requirements, version, known, gems, shared: false)
        partial = -> { partial_fix(gem_entry, requirements, version, known, gems) }
        unless fix
          suggestion = replacement_for(gem_entry, gems)
          return "#{suggestion}; #{place_of(gem_entry)}" if place_of(gem_entry)

          return [suggestion, partial.call, acceptance_of(version, known)].compact.join("; ")
        end

        limits = lasting(requirements, released_together([gem_entry.name]), [fix], gems)
        needs = needs_for(gem_entry, fix, gems)
        easy = limits.empty? && needs.empty?
        suggestion = "Update #{gem_entry.name} to #{fix}, the lowest listed version without known vulnerabilities" \
                     "#{' in the gems that are released with it' if shared}#{' that needs no other change' if easy && lower_fix?(version, fix, known)}"
        return "#{suggestion}; #{place_of(gem_entry)}" if place_of(gem_entry)

        dropped = dropped_by(gem_entry, version, fix, gems)
        return ["#{suggestion}: #{update_command(gem_entry, gems)}", dropped].compact.join("; ") if easy

        [suggestion, *needs, limits_text(limits), dropped, partial.call].compact.join("; ")
      end

      # Bundler only takes what is there.
      def place_of(gem_entry)
        return "it comes from Git, so change its branch, tag, or ref in the Gemfile, or make sure that the commit has the fixes" if gemfile_parser.from_git?(gem_entry)

        "it is in a local directory, so change it there" if gemfile_parser.local?(gem_entry)
      end

      def lower_fix?(version, fix, known)
        known.flat_map(&:named_fixes).any? do |other|
          other > Gem::Version.new(version) && other < fix && !other.prerelease? && known.none? { |advisory| advisory.vulnerable?(other) }
        end
      end

      # The gems of Rails need each other in the same version, which their limits tell already. One of them is enough for other gems.
      def needs_for(gem_entry, version, gems)
        return [] unless gemfile_parser.from_rubygems_org?(gem_entry)

        rails = UpgradeLimits::RAILS_GEMS
        unmet_needs(gem_entry, version, gems, rails.include?(gem_entry.name) ? rails : [])
          .uniq { |text| text[/needs (\S+)/, 1].then { |name| rails.include?(name) ? "rails" : name } }
      end

      # image_processing 2 no longer needs ruby-vips, so an update alone would remove that from the bundle, although Rails uses it.
      def dropped_by(gem_entry, version, fix, gems)
        name = gem_entry.name
        # The gems of Rails take over dependencies from each other.
        return if !gemfile_parser.from_rubygems_org?(gem_entry) || UpgradeLimits::RAILS_GEMS.include?(name)
        return if upgrade_index.versions_meeting(name, Gem::Requirement.new(fix.to_s)).empty?

        before, after = [version, fix].map { |item| upgrade_index.needs_of(name, Gem::Version.new(item)) }
        gone = (before.keys - after.keys - gems.map(&:name)).select { |needed| dependency_resolver&.requirements_on(needed)&.keys == [name] }
        return if gone.empty?

        # Such as faraday-multipart, which faraday needs instead of multipart-post, and which needs that itself.
        gone -= after.except(*before.keys).flat_map { |added, needed| upgrade_index.needs_of(added, upgrade_index.versions_meeting(added, needed).max).keys }
        "#{fix} no longer installs #{gone.sort.join(' and ')}, so add what you still need to the Gemfile" if gone.any?
      end

      # What an update achieves that changes nothing else.
      def partial_fix(gem_entry, requirements, version, known, gems)
        allowed = reachable_fixes(gem_entry, requirements, version, known, gems)
        before, after = [[Gem::Version.new(version)], allowed].map { |versions| versions.map { |item| known.count { |advisory| advisory.vulnerable?(item) } }.min }
        return unless after && after < before

        "until then, #{update_command(gem_entry, gems)} reduces the known vulnerabilities from #{before} to #{after}"
      end

      # Those that need no other change.
      def reachable_fixes(gem_entry, requirements, version, known, gems)
        released = released_together([gem_entry.name])
        known.flat_map(&:named_fixes).uniq.select do |fix|
          fix > Gem::Version.new(version) && !fix.prerelease? && lasting(requirements, released, [fix], gems).empty? && needs_for(gem_entry, fix, gems).empty?
        end
      end

      def update_command(gem_entry, gems)
        released = released_together([gem_entry.name])
        names = released & gems.map(&:name)
        "bundle update --conservative #{(names.any? ? names : released.last(1)).sort.join(' ')}"
      end

      # What limits the gem and those that Bundler updates with it. "rails" 6.1.3 requires "activerecord" 6.1.3, but that limits nothing.
      def requirements_on_release(gem_name, gems)
        released = released_together([gem_name])
        all = released.map do |name|
          requirements = requirements_on(name, gems).except(*released)
          name == gem_name ? requirements : requirements.transform_keys { |source| source.sub(/\Athe Gemfile\z/, "the entry of #{name} in the Gemfile") }
        end.reduce { |merged, requirements| merged.merge(requirements) { |_source, *both| Gem::Requirement.new(both.flat_map(&:as_list)) } }
        # The entry of "rails" matters more than the gems that it brings.
        all.partition { |source, _requirement| source.end_with?("the Gemfile") }.flatten(1).to_h
      end

      # "activerecord" and "actionpack" do not need each other, but "rails" needs both in its own version.
      def siblings_of(gem_name, locked_versions)
        released = released_together([gem_name])
        locked_versions.select do |name, version|
          name != gem_name && version.to_s == locked_versions[gem_name].to_s && released_together([name]).intersect?(released)
        end.keys
      end

      # The gem, and those that require exactly their own version of it.
      def released_together(names)
        @same_version_parents ||= Hash.new do |all, name|
          requirements = dependency_resolver&.requirements_on(name) || {}
          all[name] = requirements.select { |parent, requirement| exact_version(requirement) == exact_version(gemfile_parser.resolved_version(parent)) }.keys
        end
        parents = @same_version_parents.values_at(*names).flatten
        (parents - names).empty? ? names : released_together(names | parents)
      end
    end
  end
end
