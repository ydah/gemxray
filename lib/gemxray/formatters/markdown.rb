# frozen_string_literal: true

module GemXray
  module Formatters
    # For comments on pull requests, and for the summary page of a job in GitHub Actions.
    class Markdown
      def render(report)
        rows = report.results.map do |result|
          finding = [*result.reasons.map(&:detail), result.suggestion].map { |text| escape(text) }.join("<br>")
          "| #{result.severity} | #{escape(result.gem_name)} (#{result.type_label}) | #{result.locations.join('<br>')} | #{finding} |"
        end
        table = rows.empty? ? ["No issues found."] : ["| Severity | Gem | Line | Finding |", "| --- | --- | --- | --- |", *rows]
        warnings = report.warnings.flat_map { |warning| ["", "> Warning: #{escape(warning)}"] }
        update = ["", "To fix the vulnerabilities that need no other change:", "", "```", report.update_command, "```"] if report.update_command
        upgrade = ["", "To get ready for the upgrade with what needs no other change:", "", "```", report.upgrade_command, "```"] if report.upgrade_command
        add = ["", "To add the missing gems:", "", "```", report.add_command, "```"] if report.add_command
        held_back = ["", "To fix the vulnerabilities that need a change to the Gemfile, start with the versions of: #{escape(report.held_back_by.join(', '))}"] if report.held_back_by.any?

        ["## gemxray", "", *table, *update, *upgrade, *add, *held_back, *warnings].join("\n") << "\n"
      end

      private

      # Findings quote text from elsewhere, such as a README. A comment would notify everyone whose name it has with an "@",
      # also with an HTML comment in between, which GitHub removes from tables. So this adds a space without width.
      def escape(text)
        text.gsub(/\s+/, " ").gsub(/[\\`*|<\[\]]/) { |character| "\\#{character}" }.gsub("@", "@\u200B")
      end
    end
  end
end
