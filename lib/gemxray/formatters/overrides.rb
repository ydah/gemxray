# frozen_string_literal: true

require "json"
require "yaml"

module GemXray
  module Formatters
    # Prints settings that ignore the current findings, so that a project can start with a clean report.
    class Overrides
      ANALYZERS = {
        version_redundant: "version",
        development_only: "unused",
        unused_dependency: "unused",
        upgrade_blocked: "version",
        license_unknown: "license",
        license_violation: "license",
        archived: "archive",
        deprecated_yanked: "deprecated",
        deprecated_post_install_message: "deprecated",
        deprecated_readme: "deprecated",
        deprecated_replaced: "deprecated"
      }.freeze
      # Ignoring the analyzer would also hide vulnerabilities that are found later.
      NEVER_IGNORED = :security_vulnerability

      # The existing overrides are repeated because a second "overrides" key replaces the first one.
      def initialize(existing: {})
        @existing = JSON.parse(JSON.generate(existing))
      end

      def render(report)
        vulnerable = report.results.select { |result| result.reason_types.include?(NEVER_IGNORED) }
        overrides = report.results.reduce(@existing) { |settings, result| with_ignored(settings, result) }

        [
          *vulnerable.map { |result| "# #{result.gem_name} has known vulnerabilities, which are not ignored: #{result.suggestion}" },
          overrides.empty? ? "# There is nothing to ignore." : YAML.dump("overrides" => overrides).delete_prefix("---\n")
        ].join("\n")
      end

      private

      def with_ignored(settings, result)
        analyzers = (result.reason_types - [NEVER_IGNORED]).map { |type| ANALYZERS.fetch(type, type.to_s) }
        return settings if analyzers.empty?

        current = settings.fetch(result.gem_name, {})
        settings.merge(result.gem_name => current.merge("ignore" => Array(current["ignore"]) | analyzers))
      end
    end
  end
end
