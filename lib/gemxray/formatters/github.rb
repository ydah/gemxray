# frozen_string_literal: true

module GemXray
  module Formatters
    # GitHub Actions workflow commands, which show findings as annotations on the Gemfile.
    # https://docs.github.com/actions/reference/workflow-commands-for-github-actions
    class Github
      LEVELS = { danger: "error", warning: "warning", info: "notice" }.freeze

      # Findings are matched against paths relative to the repository root.
      def self.relative_path(path)
        root = ENV.values_at("GITHUB_WORKSPACE", "CI_PROJECT_DIR").find { |value| !value.to_s.empty? } || Dir.pwd
        path.delete_prefix("#{root}/")
      end

      # The path, the line, and the last line. Nobody would see a finding in a file outside of the repository, which other projects may share.
      def self.place_of(result, gemfile_path)
        path = relative_path(result.gemfile_path || gemfile_path)
        return [relative_path(gemfile_path)] if result.gemfile_path && result.gemfile_path != gemfile_path && Pathname(path).absolute?

        [path, result.gemfile_line, result.gemfile_end_line]
      end

      def initialize(gemfile_path:)
        @gemfile_path = gemfile_path
      end

      def render(report)
        # GitHub drops annotations after the tenth, and these tell how far to trust the others.
        warnings = report.warnings.map { |warning| "::warning title=gemxray::#{escape(warning)}" }
        results = report.results.empty? ? ["No issues found."] : report.results.map { |result| annotation(result) }
        [*warnings, *results].join("\n")
      end

      # Markdown for the summary page of the job, because GitHub shows only ten annotations of each level per step.
      def summary(report)
        rows = report.results.map do |result|
          finding = [*result.reasons.map(&:detail), result.suggestion].map { |text| markdown(text) }.join("<br>")
          "| #{result.severity} | #{markdown(result.gem_name)} (#{result.type_label}) | #{result.locations.join('<br>')} | #{finding} |"
        end
        table = rows.empty? ? ["No issues found."] : ["| Severity | Gem | Line | Finding |", "| --- | --- | --- | --- |", *rows]
        warnings = report.warnings.flat_map { |warning| ["", "> Warning: #{markdown(warning)}"] }
        update = ["", "To fix the vulnerabilities that need no other change:", "", "```", report.update_command, "```"] if report.update_command
        held_back = ["", "To fix the vulnerabilities that need a change to the Gemfile, start with the versions of: #{markdown(report.held_back_by.join(', '))}"] if report.held_back_by.any?

        ["## gemxray", "", *table, *update, *held_back, *warnings].join("\n") << "\n"
      end

      private

      # Findings quote text from elsewhere, such as a README.
      def markdown(text)
        text.gsub(/\s+/, " ").gsub(/[\\`*|<\[\]]/) { |character| "\\#{character}" }
      end

      def annotation(result)
        file, line, end_line = self.class.place_of(result, @gemfile_path)
        properties = { file: file, line: line, endLine: end_line,
                       title: "#{result.gem_name} (#{result.type_label})" }.compact
        message = [*result.reasons.map(&:detail), result.suggestion].join("\n")
        attributes = properties.map { |key, value| "#{key}=#{escape_property(value)}" }.join(",")

        "::#{LEVELS.fetch(result.severity)} #{attributes}::#{escape(message)}"
      end

      def escape(value)
        value.to_s.gsub("%", "%25").gsub("\r", "%0D").gsub("\n", "%0A")
      end

      def escape_property(value)
        escape(value).gsub(":", "%3A").gsub(",", "%2C")
      end
    end
  end
end
