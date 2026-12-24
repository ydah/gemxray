# frozen_string_literal: true

module GemXray
  module Analyzers
    class UnmaintainedAnalyzer < Base
      def analyze(gems)
        finder = RepositoryFinder.new(overrides: config.unmaintained_overrides, http: http)
        token = config.unmaintained_github_token
        checker = UnmaintainedChecker.new(token: token, http: http)
        threshold = Time.now - config.unmaintained_threshold_days * 86_400

        concurrent_filter_map(gems) do |gem_entry|
          next if skipped?(gem_entry)

          published = gemfile_parser.from_rubygems_org?(gem_entry)
          # GitHub allows few requests without a token, and a recent release proves activity as well.
          released_at = finder.last_release_at(gem_entry.name, published: published) if token.nil?
          next if released_at && released_at > threshold

          owner_repo = finder.find(gem_entry.name, published: published, local: gemfile_parser.local?(gem_entry))
          next unless owner_repo

          activity = checker.check(owner_repo, threshold: threshold, released_at: released_at)
          next if activity.error
          next unless activity.unmaintained?(threshold)

          build_result(
            gem_entry: gem_entry,
            type: :unmaintained,
            severity: :warning,
            detail: detail_for(owner_repo, activity, config.unmaintained_threshold_days),
            suggestion: "Review #{gem_entry.name} and consider a maintained alternative"
          )
        end
      end

      private

      def detail_for(owner_repo, activity, threshold_days)
        last_activity = activity.last_activity_at&.strftime("%Y-%m-%d") || "unknown"
        years = (threshold_days / 365.0).round(1)
        "source repository appears unmaintained: #{owner_repo} last activity was #{last_activity} (threshold: #{years} years)"
      end
    end
  end
end
