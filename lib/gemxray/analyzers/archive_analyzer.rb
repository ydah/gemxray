# frozen_string_literal: true

module GemXray
  module Analyzers
    class ArchiveAnalyzer < Base
      def analyze(gems)
        token = config.archive_github_token
        overrides = config.archive.fetch(:overrides, {})
        finder = RepositoryFinder.new(overrides: overrides, http: http)
        checker = ArchiveChecker.new(token: token, http: http)

        candidates = gems.reject { |gem_entry| skipped?(gem_entry) }
        candidates = oldest_releases_first(candidates, finder) unless token

        concurrent_filter_map(candidates) do |gem_entry|
          owner_repo = finder.find(gem_entry.name, published: gemfile_parser.from_rubygems_org?(gem_entry),
                                                   local: gemfile_parser.local?(gem_entry))
          next unless owner_repo

          result = checker.check(owner_repo)
          next unless result.archived

          build_result(
            gem_entry: gem_entry,
            type: :archived,
            severity: :warning,
            detail: "source repository is archived: #{owner_repo}",
            suggestion: "Look for a fork or an alternative that is maintained, or set archive.overrides if the project moved"
          )
        end
      end

      private

      # Without a token GitHub soon refuses requests, so they go to the gems that are most likely archived.
      def oldest_releases_first(gems, finder)
        concurrent_filter_map(gems) do |gem_entry|
          published = gemfile_parser.from_rubygems_org?(gem_entry)
          [gem_entry, finder.last_release_at(gem_entry.name, published: published) || Time.at(0)]
        end.sort_by(&:last).map(&:first)
      end
    end
  end
end
