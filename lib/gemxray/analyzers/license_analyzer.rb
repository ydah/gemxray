# frozen_string_literal: true

module GemXray
  module Analyzers
    class LicenseAnalyzer < Base
      def analyze(gems)
        fetcher = LicenseFetcher.new(http: http)

        concurrent_filter_map(gems) do |gem_entry|
          next if skipped?(gem_entry) || gemfile_parser.local?(gem_entry)

          licenses = fetcher.fetch(
            gem_entry.name,
            version: gemfile_parser.resolved_version(gem_entry.name) || gem_entry.version,
            published: gemfile_parser.from_rubygems_org?(gem_entry),
            gemspec_url: gemfile_parser.gemspec_url(gem_entry.name)
          ).licenses
          licenses.empty? ? unknown_license(gem_entry) : license_violation(gem_entry, licenses)
        end
      end

      private

      def unknown_license(gem_entry)
        build_result(
          gem_entry: gem_entry,
          type: :license_unknown,
          severity: config.license_deny_unknown? ? :danger : :warning,
          detail: "no license information found"
        )
      end

      def license_violation(gem_entry, licenses)
        allowed = config.license_allowed
        return if allowed.empty?

        matcher = LicenseMatcher.new
        violating = licenses.reject { |license| matcher.match?(license, allowed) }
        return if violating.empty?

        build_result(
          gem_entry: gem_entry,
          type: :license_violation,
          severity: :danger,
          detail: "license not in allowed list: #{violating.join(', ')}"
        )
      end
    end
  end
end
