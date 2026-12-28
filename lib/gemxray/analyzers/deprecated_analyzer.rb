# frozen_string_literal: true

module GemXray
  module Analyzers
    class DeprecatedAnalyzer < Base
      def analyze(gems)
        fetcher = DeprecatedGemFetcher.new(check_readme: config.deprecated_check_readme?, http: http)

        results = concurrent_filter_map(gems) do |gem_entry|
          next if skipped?(gem_entry)

          info = fetcher.fetch(
            gem_entry.name,
            version: resolved_version_for(gem_entry),
            published: gemfile_parser.from_rubygems_org?(gem_entry)
          )
          next unless info.deprecated?

          build_deprecated_result(gem_entry, info)
        end
        results + yanked_dependencies(gems, fetcher)
      end

      private

      # "bundle install" fails without these as well. Whether they are deprecated is up to the gems that need them.
      def yanked_dependencies(gems, fetcher)
        concurrent_filter_map(gemfile_parser.dependency_entries(gems)) do |gem_entry|
          next if skipped?(gem_entry) || !gemfile_parser.from_rubygems_org?(gem_entry) || !fetcher.yanked?(gem_entry.name, gem_entry.version)

          result = build_result(
            gem_entry: gem_entry, type: :deprecated_yanked, severity: :danger,
            detail: "#{gem_entry.name} #{gem_entry.version} has been yanked from RubyGems",
            suggestion: "Update #{gem_entry.name} to a version that is still available: bundle update --conservative #{gem_entry.name}"
          )
          with_path(result, gem_entry, gems)
        end
      end

      def build_deprecated_result(gem_entry, info)
        first, *rest = reasons_for(gem_entry, info)
        result = build_result(
          gem_entry: gem_entry,
          type: first.fetch(:type),
          severity: first.fetch(:severity),
          detail: first.fetch(:detail),
          suggestion: suggestion_for(gem_entry, info)
        )

        rest.each do |reason|
          result.add_reason(
            type: reason.fetch(:type),
            severity: reason.fetch(:severity),
            detail: reason.fetch(:detail)
          )
        end

        result
      end

      def suggestion_for(gem_entry, info)
        return "Update #{gem_entry.name} to a version that is still available" if info.yanked
        return "Replace #{gem_entry.name} with #{info.successor}" if info.successor

        "Review #{gem_entry.name} and replace it with a maintained alternative"
      end

      def reasons_for(gem_entry, info)
        reasons = []
        version = info.version || resolved_version_for(gem_entry) || "unknown version"

        if info.yanked
          reasons << {
            type: :deprecated_yanked,
            severity: :danger,
            detail: "#{gem_entry.name} #{version} has been yanked from RubyGems"
          }
        end

        if info.post_install_deprecated?
          reasons << {
            type: :deprecated_post_install_message,
            severity: :warning,
            detail: "post_install_message marks #{gem_entry.name} as deprecated"
          }
        end

        if info.readme_notice
          source = info.readme_url ? ": #{info.readme_url}" : ""
          reasons << {
            type: :deprecated_readme,
            severity: :warning,
            detail: "README says \"#{info.readme_notice}\"#{source}"
          }
        end

        if info.successor && reasons.empty?
          reasons << {
            type: :deprecated_replaced,
            severity: :warning,
            detail: "#{gem_entry.name} ended and was replaced by #{info.successor}"
          }
        end

        reasons
      end
    end
  end
end
