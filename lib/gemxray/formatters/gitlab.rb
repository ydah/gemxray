# frozen_string_literal: true

require_relative "sarif"

module GemXray
  module Formatters
    # The report that GitLab shows in merge requests. The rules and the way to tell findings apart are those of SARIF.
    # https://docs.gitlab.com/ci/testing/code_quality/#code-quality-report-format
    class Gitlab < Sarif
      LEVELS = { danger: "critical", warning: "major", info: "info" }.freeze

      def render(report)
        JSON.pretty_generate(findings(report))
      end

      private

      def finding(result, type, reasons)
        path, line = Github.place_of(result, @gemfile_path, reasons)
        gemfile, = Github.place_of(result, @gemfile_path, [])
        {
          description: description(result, reasons),
          check_name: rule_id(type),
          # Findings with the same fingerprint are shown once, but a repository can have several Gemfiles.
          fingerprint: Digest::SHA256.hexdigest("#{gemfile} #{fingerprint(result.gem_name, type, reasons)}"),
          severity: LEVELS.fetch(severity_of(result, reasons)),
          location: { path: path, lines: { begin: line || 1 } }
        }
      end

      # GitLab shows it as one paragraph, so dozens of vulnerabilities would be hard to read.
      def description(result, reasons)
        first, *others = reasons.reject(&:path?).map(&:detail)
        message(result, [others.empty? ? first : "#{first} (and #{others.length} more)"]).gsub(/\s*\n\s*/, ". ")
      end
    end
  end
end
