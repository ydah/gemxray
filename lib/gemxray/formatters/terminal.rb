# frozen_string_literal: true

module GemXray
  module Formatters
    class Terminal
      HEADER = "🧹 gemxray scan results"
      SEPARATOR = "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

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
            result.reasons.each_with_index do |reason, index|
              marker = index == result.reasons.length - 1 ? "└─" : "├─"
              lines << "  #{marker} #{reason.detail}"
            end
            lines << "  → #{result.advice}" if result.advice
            lines << ""
          end
        end

        summary = report.summary
        lines << SEPARATOR
        lines << "Total: #{summary[:total]} (DANGER: #{summary[:danger]}, WARNING: #{summary[:warning]}, INFO: #{summary[:info]})"
        lines << "To update the vulnerable gems that nothing holds back: #{report.update_command}" if report.update_command
        lines.join("\n")
      end

      private

      def severity_label(severity)
        label = "[#{severity.to_s.upcase}]"
        @color ? "\e[#{COLORS.fetch(severity)}m#{label}\e[0m" : label
      end
    end
  end
end
