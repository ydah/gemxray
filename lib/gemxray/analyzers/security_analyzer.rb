# frozen_string_literal: true

module GemXray
  module Analyzers
    class SecurityAnalyzer < Base
      MAX_LISTED_LIMITS = 3

      def analyze(gems)
        fetcher = SecurityAdvisoryFetcher.new(
          advisory_db_path: config.security_advisory_db_path,
          cache_ttl: config.cache_ttl,
          http: http,
          warnings: warnings
        )
        locked_versions = gemfile_parser.locked_versions
        ignored = config.security_ignored_advisories
        warnings.concat(gemfile_parser.insecure_sources.map { |address| "#{address} is not encrypted, so gems from there can be replaced on the way" })
        unless File.exist?(gemfile_parser.lockfile_path)
          warnings << "there is no lockfile, so only gems with an exact version in the Gemfile were checked for vulnerabilities"
        end

        hidden = []
        results = security_entries(gems, locked_versions).filter_map do |gem_entry|
          version = exact_version(gem_entry.version)
          next unless version

          known = fetcher.fetch(gem_entry.name).reject { |advisory| advisory.identifiers.intersect?(ignored) || only_for_jruby?(advisory) }
          advisories = known.select { |advisory| advisory.vulnerable?(version) }
          next if advisories.empty?

          if skipped?(gem_entry)
            hidden << gem_entry.name
            next
          end

          requirements = requirements_on(gem_entry.name, gems)
          fix = final_release(gem_entry, lowest_fix(version, known, requirements.values), known)
          build_security_result(gem_entry, version, advisories, suggestion_for(gem_entry, fix, requirements, version, known))
            .then { |result| with_path(result, gem_entry, gems) }
        end
        warn_about(hidden)
        results
      rescue SecurityAdvisoryFetcher::UnavailableError => e
        warnings << e.message
        []
      end

      private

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

      # A version that fixes one advisory may be affected by another. Those that need no other change come first.
      def lowest_fix(version, advisories, requirements)
        candidates = advisories.flat_map(&:named_fixes).select { |fix| fix > Gem::Version.new(version) }
        candidates.reject { |fix| advisories.any? { |advisory| advisory.vulnerable?(fix) } }
                  .min_by { |fix| [requirements.count { |requirement| !requirement.satisfied_by?(fix) }.clamp(0, 1), fix.prerelease? ? 1 : 0, fix] }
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

      def suggestion_for(gem_entry, fix, requirements, version, known)
        limits = fix ? requirements.reject { |_source, requirement| requirement.satisfied_by?(fix) } : {}
        suggestion = "Update #{gem_entry.name} to #{fix}, the lowest listed version without known vulnerabilities"
        suggestion = "Consider replacing #{gem_entry.name}, no version without known vulnerabilities is listed" unless fix
        return "#{suggestion}: #{update_command(gem_entry)}" if fix && limits.empty?

        [suggestion, limits_text(limits), partial_fix(gem_entry, requirements.values, version, known)].compact.join("; ")
      end

      def limits_text(limits)
        return if limits.empty?

        listed = limits.first(MAX_LISTED_LIMITS).map { |source, requirement| "#{source} (#{requirement})" }
        listed << "#{limits.length - listed.length} more" if limits.length > listed.length
        "what requires an older version has to change too: #{listed.join(', ')}"
      end

      # What an update achieves that changes nothing else.
      def partial_fix(gem_entry, requirements, version, known)
        current = Gem::Version.new(version)
        allowed = known.flat_map(&:named_fixes).select do |fix|
          fix > current && !fix.prerelease? && requirements.all? { |requirement| requirement.satisfied_by?(fix) }
        end
        before, after = [[current], allowed].map { |versions| versions.map { |item| known.count { |advisory| advisory.vulnerable?(item) } }.min }
        return unless after && after < before

        "until then, #{update_command(gem_entry)} reduces the known vulnerabilities from #{before} to #{after}"
      end

      def update_command(gem_entry)
        "bundle update --conservative #{gem_entry.name}"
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
    end
  end
end
