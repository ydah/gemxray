# frozen_string_literal: true

require "digest/sha2"
require "json"
require "uri"

module GemXray
  module Formatters
    # The format that GitHub code scanning and other tools import.
    # https://docs.github.com/en/code-security/code-scanning/integrating-with-code-scanning/sarif-support-for-code-scanning
    class Sarif
      SCHEMA = "https://json.schemastore.org/sarif-2.1.0.json"
      GUIDE = "https://ydah.github.io/gemxray/reference/analyzers/"
      LEVELS = { danger: "error", warning: "warning", info: "note" }.freeze
      # The analyzer that explains each type of finding, and a title.
      RULES = {
        unused: ["unused", "Unused gem"],
        redundant: ["redundant", "Gem that another gem already installs"],
        version_redundant: ["version", "Gem that Ruby or Rails already provides"],
        development_only: ["unused", "Gem that only development needs, but that production installs"],
        unused_dependency: ["unused", "Unused dependency in a gemspec"],
        upgrade_blocked: ["version", "Gem that does not allow another version of Ruby or Rails"],
        missing: ["missing", "Gem that the code needs, but that the lockfile lacks or production does not load"],
        end_of_life: ["security", "Ruby or Rails without security fixes"],
        security_vulnerability: ["security", "Gem with known vulnerabilities"],
        license_unknown: ["license", "Gem without license information"],
        license_violation: ["license", "Gem with a license that is not allowed"],
        archived: ["archive", "Gem with an archived repository"],
        deprecated_yanked: ["deprecated", "Yanked gem version"],
        deprecated_post_install_message: ["deprecated", "Gem that calls itself deprecated when it is installed"],
        deprecated_readme: ["deprecated", "Gem that calls itself deprecated in its README"],
        deprecated_replaced: ["deprecated", "Gem that was replaced by another one"],
        unmaintained: ["unmaintained", "Gem without recent activity"]
      }.freeze

      def initialize(gemfile_path:)
        @gemfile_path = gemfile_path
      end

      def render(report)
        JSON.pretty_generate(
          "$schema": SCHEMA,
          version: "2.1.0",
          runs: [{
            tool: { driver: { name: "gemxray", version: report.version, informationUri: GUIDE, rules: RULES.keys.map { |type| rule(type) } } },
            invocations: [{ executionSuccessful: true, toolExecutionNotifications: report.warnings.map { |text| notification(text) } }],
            results: findings(report)
          }]
        )
      end

      private

      def findings(report)
        report.results.flat_map { |result| result.reasons.group_by(&:type).map { |type, reasons| finding(result, type, reasons) } }
      end

      def rule(type)
        analyzer, title = RULES.fetch(type)
        help = "#{GUIDE}##{analyzer}"
        {
          id: rule_id(type), shortDescription: { text: title }, fullDescription: { text: title }, helpUri: help,
          help: { text: "See #{help}", markdown: "See the [#{analyzer} analyzer](#{help})." },
          properties: { tags: [%i[security_vulnerability end_of_life].include?(type) ? "security" : "maintainability"] }
        }
      end

      def finding(result, type, reasons)
        {
          ruleId: rule_id(type),
          level: LEVELS.fetch(severity_of(result, reasons)),
          message: { text: message(result, reasons.map(&:detail)) },
          locations: [location(result)],
          partialFingerprints: { primaryLocationLineHash: fingerprint(result.gem_name, type, reasons) }
        }
      end

      # A gem can have findings of several levels, unless the settings give it one.
      def severity_of(result, reasons)
        inferred, own = [result.reasons, reasons].map { |list| list.map(&:severity).min_by { |value| Result::SEVERITIES.fetch(value) } }
        result.severity == inferred ? own : result.severity
      end

      # Only the first line is shown where space is limited, so it has to name the gem.
      def message(result, details)
        name = "#{result.gem_name}: " unless details.first.start_with?("#{result.gem_name} ")
        "#{name}#{[*details, result.suggestion].join("\n")}"
      end

      # Results without a location are not shown, so gems outside the Gemfile are reported on its first line.
      def location(result)
        path, line, end_line = Github.place_of(result, @gemfile_path)
        region = { startLine: line || 1, endLine: end_line || 1 }
        { physicalLocation: { artifactLocation: { uri: URI::DEFAULT_PARSER.escape(path) }, region: region } }
      end

      # Tells apart gems on the same line. A new vulnerability is a new finding, even if an earlier one was dismissed.
      def fingerprint(gem_name, type, reasons)
        advisories = reasons.flat_map { |reason| reason.detail.scan(/\b(?:CVE|GHSA|OSVDB)-[\w-]+/) }.uniq.sort
        "#{Digest::SHA256.hexdigest([gem_name, type, *advisories].join(' '))[0, 16]}:1"
      end

      def notification(text)
        { level: "warning", message: { text: text } }
      end

      def rule_id(type)
        type.to_s.tr("_", "-")
      end
    end
  end
end
