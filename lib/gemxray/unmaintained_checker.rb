# frozen_string_literal: true

require "time"

module GemXray
  class UnmaintainedChecker
    GITHUB_API = "https://api.github.com/repos/"

    NOT_FOUND = "repository not found"

    ActivityResult = Struct.new(:owner_repo, :pushed_at, :latest_release_at, :error, keyword_init: true) do
      def last_activity_at
        [parse_time(pushed_at), parse_time(latest_release_at)].compact.max
      end

      def unmaintained?(threshold_time)
        activity = last_activity_at
        activity && activity < threshold_time
      end

      def repository_missing?
        error == NOT_FOUND
      end

      private

      def parse_time(value)
        Time.parse(value.to_s)
      rescue ArgumentError
        nil
      end
    end

    def initialize(token:, http: HttpClient.new)
      @token = token
      @http = http
    end

    # Releases are only looked up when pushes alone do not prove activity since +threshold+.
    def check(owner_repo, threshold: nil, released_at: nil)
      repository = get(owner_repo)
      return failed(owner_repo, repository) unless repository.json

      activity = ActivityResult.new(owner_repo: owner_repo, pushed_at: repository.json["pushed_at"], latest_release_at: released_at)
      return activity if released_at
      return activity if threshold && activity.last_activity_at && !activity.unmaintained?(threshold)

      release = get("#{owner_repo}/releases/latest")
      return failed(owner_repo, release) unless release.json || release.not_found?

      activity.latest_release_at = release.json["published_at"] if release.json
      activity
    end

    private

    def get(path)
      @http.get("#{GITHUB_API}#{path}", token: @token)
    end

    def failed(owner_repo, response)
      error = response.not_found? ? NOT_FOUND : response.error
      ActivityResult.new(owner_repo: owner_repo, error: error || "invalid response")
    end
  end
end
