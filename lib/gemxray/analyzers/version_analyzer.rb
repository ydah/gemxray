# frozen_string_literal: true

module GemXray
  module Analyzers
    class VersionAnalyzer < Base
      OTHER_RUBIES = /\A(?:jruby|rbx|truffleruby)/.freeze

      def analyze(gems)
        ruby_version = gemfile_parser.ruby_version
        rails_version = gemfile_parser.rails_version(gems)
        default_gems = stdgems_client.lasting_default_gems_for(ruby_version)

        gems.each_with_object([]) do |gem_entry, results|
          next if skipped?(gem_entry) || only_for_other_rubies?(gem_entry)

          if default_gems.include?(gem_entry.name) && !gem_entry.pinned_version? && !gemfile_parser.sets_source?(gem_entry)
            results << build_result(
              gem_entry: gem_entry,
              type: :version_redundant,
              severity: :warning,
              detail: "Ruby #{ruby_version} already ships this as a default gem"
            )
          end

          change = rails_knowledge.find_removal(gem_entry.name, rails_version)
          next if change.nil? || (change.dependency_of_rails && gem_entry.pinned_version?)

          results << build_result(
            gem_entry: gem_entry,
            type: :version_redundant,
            severity: :warning,
            detail: "since Rails #{change.since}, #{change.reason}"
          )
        end
      end

      private

      def only_for_other_rubies?(gem_entry)
        platforms = Array(gem_entry.options[:platforms])
        platforms.any? && platforms.all?(OTHER_RUBIES)
      end
    end
  end
end
