# frozen_string_literal: true

module GemXray
  class ArchiveChecker
    GITHUB_API = "https://api.github.com/repos/"

    ArchiveResult = Struct.new(:owner_repo, :archived, :error, keyword_init: true)

    def initialize(token:, http: HttpClient.new)
      @token = token
      @http = http
    end

    def check(owner_repo)
      response = @http.get("#{GITHUB_API}#{owner_repo}", token: @token)
      error = response.not_found? ? "repository not found" : response.error
      data = response.json
      ArchiveResult.new(owner_repo: owner_repo, archived: data && data["archived"] == true, error: error)
    end
  end
end
