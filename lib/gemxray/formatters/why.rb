# frozen_string_literal: true

module GemXray
  module Formatters
    class Why
      MAX_GEMS = 10
      MAX_WIDTH = 100

      def initialize(explanation)
        @explanation = explanation
      end

      def lines
        [heading, *usage_lines, *finding_lines, *gem_lines, *ignored_line].map { |line| line.gsub(/\p{Cf}/, "") }
      end

      private

      attr_reader :explanation

      def heading
        gem_entry = explanation.gem_entry
        path = explanation.installed_through
        place = gem_entry.line_number ? Result::Location.new(gem_entry.gemfile_path, gem_entry.line_number).to_s : "Gemfile"
        "#{gem_entry.name} is #{path ? "installed through #{path.join(' -> ')}" : "declared in #{place}"}"
      end

      def usage_lines
        shown = explanation.usages.first(UsageFinder::MAX_USAGES)
        [
          *("Not reported as unused, because #{explanation.reason}." if explanation.reason),
          *("Used by the code:" if shown.any?),
          *shown.map { |usage| "  #{[GemXray.display_path(usage.path), usage.line, *shortened(usage.text)].compact.join(':')}" },
          *("  and other files" if explanation.usages.length > shown.length)
        ]
      end

      def shortened(text)
        return if text.nil?

        plain = GemXray.plain(text)
        " #{plain.length > MAX_WIDTH ? "#{plain[0, MAX_WIDTH]}..." : plain}"
      end

      def finding_lines
        return explanation.finding.reasons.map { |reason| "Unused: #{reason.detail}" } if explanation.finding

        "Your code does not use it." if explanation.usages.empty? && explanation.reason.nil?
      end

      def gem_lines
        shown = explanation.needed_by.sort.first(MAX_GEMS).map { |name, requirement| requirement.none? ? name : "#{name} (#{requirement})" }
        more = explanation.needed_by.length - shown.length
        "Needed by: #{shown.join(', ')}#{", and #{more} more" if more.positive?}" if shown.any?
      end

      def ignored_line
        "The settings or a comment in the Gemfile keep it from being reported as unused." if explanation.ignored
      end
    end
  end
end
