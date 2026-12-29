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

      # The names are those of "gemxray scan --format json".
      def to_h
        {
          gem_name: explanation.gem_name,
          in_bundle: explanation.in_bundle,
          gemfile_locations: explanation.locations.map(&:to_h),
          installed_through: explanation.installed_through,
          usages: shown_usages.map { |usage| { path: usage.path, line: usage.line, text: shortened(usage.text) } },
          more_usages: more_usages?,
          reason: explanation.reason,
          finding: explanation.finding&.to_h,
          needed_by: explanation.needed_by.sort.map { |name, requirement| { gem_name: name, requirement: requirement.to_s } },
          ignored: explanation.ignored,
          warnings: explanation.warnings
        }
      end

      private

      attr_reader :explanation

      def shown_usages
        explanation.usages.first(UsageFinder::MAX_USAGES)
      end

      def more_usages?
        explanation.usages.length > UsageFinder::MAX_USAGES
      end

      def heading
        return "#{explanation.gem_name} is not in the bundle" unless explanation.in_bundle

        path = explanation.installed_through
        return "#{explanation.gem_name} is installed through #{path.join(' -> ')}" if path

        places = explanation.locations.empty? ? ["the Gemfile"] : explanation.locations.map(&:to_s).uniq
        "#{explanation.gem_name} is declared in #{places.join(', ')}"
      end

      def usage_lines
        [
          *("Not reported as unused, because #{explanation.reason}." if explanation.reason),
          *((explanation.in_bundle ? "Used by the code:" : "The code still seems to use it:") if shown_usages.any?),
          *shown_usages.map { |usage| "  #{[GemXray.display_path(usage.path), usage.line, *(" #{shortened(usage.text)}" if usage.text)].compact.join(':')}" },
          *("  and other files" if more_usages?)
        ]
      end

      def shortened(text)
        return if text.nil?

        plain = GemXray.plain(text)
        plain.length > MAX_WIDTH ? "#{plain[0, MAX_WIDTH]}..." : plain
      end

      def finding_lines
        if explanation.finding
          label = explanation.finding.type_label == "development-only" ? "In the wrong group" : "Unused"
          return explanation.finding.reasons.map { |reason| "#{label}: #{reason.detail}" }
        end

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
