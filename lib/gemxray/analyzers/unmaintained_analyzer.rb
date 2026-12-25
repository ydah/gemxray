# frozen_string_literal: true

module GemXray
  module Analyzers
    class UnmaintainedAnalyzer < Base
      def analyze(gems)
        threshold = Time.now - config.unmaintained_threshold_days * 86_400

        concurrent_filter_map(gems) do |gem_entry|
          detail = inactivity_of(gem_entry, threshold) unless skipped?(gem_entry)
          next unless detail

          build_result(
            gem_entry: gem_entry,
            type: :unmaintained,
            severity: :warning,
            detail: "#{detail} (threshold: #{(config.unmaintained_threshold_days / 365.0).round(1)} years)",
            suggestion: "Review #{gem_entry.name} and consider a maintained alternative"
          )
        end
      end

      private

      # nil when the gem is active or nothing is known about it.
      def inactivity_of(gem_entry, threshold)
        # GitHub allows few requests without a token, and a recent release proves activity as well.
        released_at = last_release_at(gem_entry) if token.nil?
        return if released_at && released_at > threshold

        owner_repo = finder.find(gem_entry.name, published: gemfile_parser.from_rubygems_org?(gem_entry), local: gemfile_parser.local?(gem_entry))
        activity = checker.check(owner_repo, threshold: threshold, released_at: released_at) if owner_repo
        return release_inactivity(gem_entry, owner_repo, threshold) if activity.nil? || activity.repository_missing?

        detail_for(owner_repo, activity) if activity.unmaintained?(threshold)
      end

      # Without a repository, the last release is the only sign of activity.
      def release_inactivity(gem_entry, owner_repo, threshold)
        released_at = last_release_at(gem_entry)
        return unless released_at && released_at < threshold

        repository = owner_repo ? "its repository #{owner_repo} no longer exists on GitHub" : "it names no GitHub repository"
        "the last release was on #{released_at.strftime('%Y-%m-%d')}, and #{repository}"
      end

      def last_release_at(gem_entry)
        finder.last_release_at(gem_entry.name, published: gemfile_parser.from_rubygems_org?(gem_entry))
      end

      def finder
        @finder ||= RepositoryFinder.new(overrides: config.unmaintained_overrides, http: http)
      end

      def checker
        @checker ||= UnmaintainedChecker.new(token: token, http: http)
      end

      def token
        config.unmaintained_github_token
      end

      def detail_for(owner_repo, activity)
        last_activity = activity.last_activity_at&.strftime("%Y-%m-%d") || "unknown"
        "source repository appears unmaintained: #{owner_repo} last activity was #{last_activity}"
      end
    end
  end
end
