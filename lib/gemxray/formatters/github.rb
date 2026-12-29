# frozen_string_literal: true

module GemXray
  module Formatters
    # GitHub Actions workflow commands, which show findings as annotations on the Gemfile, or on code that needs another gem.
    # https://docs.github.com/actions/reference/workflow-commands-for-github-actions
    class Github
      LEVELS = { danger: "error", warning: "warning", info: "notice" }.freeze

      # Findings are matched against paths relative to the repository root.
      def self.relative_path(path)
        root = ENV.values_at("GITHUB_WORKSPACE", "CI_PROJECT_DIR").find { |value| !value.to_s.empty? } || Dir.pwd
        # On Windows, the variable has backslashes.
        path.delete_prefix("#{root.tr(File::ALT_SEPARATOR || '/', '/').chomp('/')}/")
      end

      # The path, the line, and the last line. Nobody would see a finding in a file outside of the repository, which other projects may share.
      # The code is what a pull request changes, so findings about gems outside of the Gemfile are best shown there.
      def self.place_of(result, gemfile_path, reasons = result.reasons)
        code = reasons.first&.place if result.locations.empty?
        return [relative_path(code.path), code.line, code.line] if code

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

      private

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
