# frozen_string_literal: true

require "json"
require "net/http"
require "uri"

module GemXray
  module Editors
    class GithubApiClient
      API_BASE = URI("https://api.github.com").freeze

      attr_reader :warnings

      def initialize(token:, repository:)
        @token = token
        @repository = repository
        @warnings = []
      end

      def create_pull_request(base:, head:, title:, body:, labels:, reviewers:)
        pr = post_json("/repos/#{repository}/pulls", {
                         title: title,
                         head: head,
                         base: base,
                         body: body
                       })

        issue_number = pr.fetch("number")
        add("labels", labels) { post_json("/repos/#{repository}/issues/#{issue_number}/labels", { labels: labels }) }
        add("reviewers", reviewers) { post_json("/repos/#{repository}/pulls/#{issue_number}/requested_reviewers", { reviewers: reviewers }) }

        pr.fetch("html_url")
      end

      private

      attr_reader :token, :repository

      # The pull request exists by now, so nothing that follows may make it look like a failure.
      def add(name, values)
        yield unless values.empty?
      rescue Error => e
        warnings << "the pull request has no #{name}: #{e.message}"
      end

      def post_json(path, payload)
        uri = API_BASE.dup
        uri.path = path

        response = HttpClient.start(uri) do |http|
          request = Net::HTTP::Post.new(uri)
          request["Accept"] = "application/vnd.github+json"
          request["Authorization"] = "Bearer #{token}"
          request["X-GitHub-Api-Version"] = "2022-11-28"
          request["Content-Type"] = "application/json"
          request.body = JSON.dump(payload)
          http.request(request)
        end

        raise Error, "GitHub API request failed: #{response.code} #{response.body}" unless response.is_a?(Net::HTTPSuccess)

        JSON.parse(response.body)
      rescue SystemCallError, SocketError, IOError, Timeout::Error, OpenSSL::SSL::SSLError, JSON::ParserError => e
        raise Error, "GitHub API request failed: #{e.message}"
      end
    end
  end
end
