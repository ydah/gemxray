# frozen_string_literal: true

module GemXray
  module Analyzers
    class LicenseAnalyzer < Base
      def analyze(gems)
        fetcher = LicenseFetcher.new(http: http)

        concurrent_filter_map(gems + dependencies_of(gems)) do |gem_entry|
          next if skipped?(gem_entry) || gemfile_parser.local?(gem_entry)

          info = fetcher.fetch(
            gem_entry.name,
            version: gemfile_parser.resolved_version(gem_entry.name) || gem_entry.version,
            published: gemfile_parser.from_rubygems_org?(gem_entry),
            github: gemfile_parser.github_revisions[gem_entry.name]
          )
          result = info.licenses.empty? ? unknown_license(gem_entry, info) : license_violation(gem_entry, info.licenses)
          result && with_path(result, gem_entry, gems)
        end
      end

      private

      def dependencies_of(gems)
        return [] unless config.license_dependencies?

        if gemfile_parser.locked_versions.empty?
          warnings << "there is no lockfile, so only the licenses of the gems in the Gemfile were checked"
        end
        gemfile_parser.dependency_entries(gems)
      end

      def unknown_license(gem_entry, info)
        detail = "no license information found"
        look = "Look"
        if info.source == :unknown
          detail = "the license is unknown, because the gem is not installed and could not be read online"
          look = "Run bundle install and check again, or look"
        end

        build_result(
          gem_entry: gem_entry,
          type: :license_unknown,
          severity: config.license_deny_unknown? ? :danger : :warning,
          detail: detail,
          suggestion: "#{look} for the license in the repository of the gem, and #{acceptance_of(gem_entry)}"
        )
      end

      def license_violation(gem_entry, licenses)
        allowed = config.license_allowed
        return if allowed.empty?

        matcher = LicenseMatcher.new
        permitted, violating = licenses.partition { |license| matcher.match?(license, allowed) }
        return if violating.empty?

        # Many gems with several licenses let their users choose, but the gemspec does not tell.
        choice = " (the gem also names #{permitted.join(', ')}, which is allowed)" if permitted.any?

        build_result(
          gem_entry: gem_entry,
          type: :license_violation,
          severity: :danger,
          detail: "license not in allowed list: #{violating.join(', ')}#{choice}",
          suggestion: "Replace the gem, add the license to license.allowed, or #{acceptance_of(gem_entry)}"
        )
      end

      def acceptance_of(gem_entry)
        "accept it for this gem only with overrides.#{gem_entry.name}.ignore: [license]"
      end
    end
  end
end
