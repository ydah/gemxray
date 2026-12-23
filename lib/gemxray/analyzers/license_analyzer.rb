# frozen_string_literal: true

module GemXray
  module Analyzers
    class LicenseAnalyzer < Base
      def analyze(gems)
        allowed = config.license_allowed
        deny_unknown = config.license_deny_unknown?
        fetcher = LicenseFetcher.new(http: http)
        matcher = LicenseMatcher.new

        concurrent_filter_map(gems) do |gem_entry|
          next if skipped?(gem_entry) || gemfile_parser.local?(gem_entry)

          info = fetcher.fetch(
            gem_entry.name,
            version: gemfile_parser.resolved_version(gem_entry.name) || gem_entry.version,
            published: gemfile_parser.from_rubygems_org?(gem_entry)
          )

          if info.licenses.empty?
            build_result(
              gem_entry: gem_entry,
              type: :license_unknown,
              severity: deny_unknown ? :danger : :warning,
              detail: "no license information found"
            )
          elsif allowed.any?
            violating = info.licenses.reject { |lic| matcher.match?(lic, allowed) }
            next if violating.empty?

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
  end
end
