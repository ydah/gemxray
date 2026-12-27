# frozen_string_literal: true

module GemXray
  module Formatters
    # The report that CircleCI, Jenkins, and others show as test results. Each finding is a test.
    # https://github.com/testmoapp/junitxml
    class Junit
      # +fails+ tells for a severity whether it fails the build. Other findings are skipped tests.
      def initialize(gemfile_path:, fails:)
        @gemfile_path = gemfile_path
        @fails = fails
      end

      def render(report)
        failures, others = report.results.partition { |result| @fails.call(result.severity) }
        counts = %(name="gemxray" tests=#{attribute([report.results.length, 1].max)} failures=#{attribute(failures.length)})
        # Jenkins takes a report without tests for a mistake.
        cases = report.results.empty? ? [%(    <testcase classname="gemxray" name="No issues found"/>)] : report.results.map { |result| test_case(result) }
        [
          %(<?xml version="1.0" encoding="UTF-8"?>),
          "<testsuites #{counts}>",
          %(  <testsuite #{counts} errors="0" skipped=#{attribute(others.length)}>),
          *cases,
          *("    <system-err>#{text(report.warnings)}</system-err>" if report.warnings.any?),
          "  </testsuite>",
          "</testsuites>"
        ].join("\n")
      end

      private

      def test_case(result)
        path, line = Github.place_of(result, @gemfile_path)
        details = result.reasons.map(&:detail)
        outcome = @fails.call(result.severity) ? "failure type=#{attribute(result.severity)}" : "skipped"

        # The schema of Jenkins has no attributes for the file and the line.
        "    <testcase classname=#{attribute(path)} name=#{attribute("#{result.gem_name} (#{result.type_label})")}>\n" \
          "      <#{outcome} message=#{attribute("#{result.severity}: #{details.first}")}>#{text([[path, line].compact.join(":"), *details, result.suggestion].compact)}</#{outcome[/\w+/]}>\n" \
          "    </testcase>"
      end

      def attribute(value)
        GemXray.plain(value.to_s).encode(xml: :attr)
      end

      def text(lines)
        lines.flat_map(&:lines).map { |line| GemXray.plain(line.chomp) }.join("\n").encode(xml: :text)
      end
    end
  end
end
