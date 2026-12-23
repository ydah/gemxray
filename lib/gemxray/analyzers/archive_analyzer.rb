# frozen_string_literal: true

module GemXray
  module Analyzers
    class ArchiveAnalyzer < Base
      def analyze(gems)
        token = config.archive_github_token
        overrides = config.archive.fetch(:overrides, {})
        finder = RepositoryFinder.new(overrides: overrides, http: http)
        checker = ArchiveChecker.new(token: token, http: http)

        concurrent_filter_map(gems) do |gem_entry|
          next if skipped?(gem_entry)

          owner_repo = finder.find(gem_entry.name, published: gemfile_parser.from_rubygems_org?(gem_entry))
          next unless owner_repo

          result = checker.check(owner_repo)
          next unless result.archived

          build_result(
            gem_entry: gem_entry,
            type: :archived,
            severity: :warning,
            detail: "source repository is archived: #{owner_repo}"
          )
        end
      end
    end
  end
end
