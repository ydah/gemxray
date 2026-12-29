# frozen_string_literal: true

module GemXray
  module Formatters
    class Terminal
      HEADER = "🧹 gemxray scan results"
      SEPARATOR = "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

      # An old version can have dozens, which would hide the other findings. The most severe ones come first.
      SHOWN_VULNERABILITIES = 5
      COLORS = { danger: 31, warning: 33, info: 36 }.freeze

      def initialize(color: false)
        @color = color
      end

      def render(report)
        lines = [HEADER, SEPARATOR, ""]

        if report.results.empty?
          lines << "No issues found."
        else
          report.results.each do |result|
            lines << ["#{severity_label(result.severity)} #{result.gem_name} (#{result.type_label})", *result.locations].join(" ")
            *others, last = details_of(result)
            lines.concat(others.map { |detail| "  ├─ #{detail}" })
            lines << "  └─ #{last}" if last
            lines << "  → #{result.advice}" if result.advice
            lines << ""
          end
        end

        summary = report.summary
        lines << SEPARATOR
        lines << "Total: #{summary[:total]} (DANGER: #{summary[:danger]}, WARNING: #{summary[:warning]}, INFO: #{summary[:info]})"
        lines << "To fix the vulnerabilities that need no other change: #{report.update_command}" if report.update_command
        lines << "To get ready for the upgrade with what needs no other change: #{report.upgrade_command}" if report.upgrade_command
        lines << "To add the missing gems: #{report.add_command}" if report.add_command
        lines << "To fix the vulnerabilities that need a change to the Gemfile, start with the versions of: #{report.held_back_by.join(', ')}" if report.held_back_by.any?
        lines.join("\n")
      end

      private

      def details_of(result)
        hidden = result.reasons.select { |reason| reason.type == :security_vulnerability && !reason.path? }.drop(SHOWN_VULNERABILITIES)
        return result.details if hidden.length < 2

        [*(result.details - hidden.map(&:detail)), "#{hidden.length} more vulnerabilities (--format json lists all of them)"]
      end

      def severity_label(severity)
        label = "[#{severity.to_s.upcase}]"
        @color ? "\e[#{COLORS.fetch(severity)}m#{label}\e[0m" : label
      end
    end
  end
end
