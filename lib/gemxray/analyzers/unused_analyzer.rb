# frozen_string_literal: true

module GemXray
  module Analyzers
    class UnusedAnalyzer < Base
      KNOWN_DEV_TOOLS = %w[
        annotate annotaterb better_errors binding_of_caller brakeman bundler-audit byebug codecov
        database_consistency debug derailed_benchmarks erb_lint factory_bot factory_bot_rails faker foreman haml_lint
        i18n-tasks irb kamal lefthook listen overcommit parallel_tests racc rake rbs reek rspec rspec-core rspec-rails
        ruby-lsp ruby-prof rubycritic slim_lint solargraph sorbet stackprof steep tapioca yard
      ].freeze
      # Plugins of these tools are loaded by the tool itself.
      DEV_TOOL_FAMILIES = /\A(?:capistrano|guard|pry|rubocop|ruby-lsp|simplecov|spring|standard)(?:[-_]|\z)/.freeze

      def analyze(gems)
        concurrent_filter_map(gems) do |gem_entry|
          next if skipped?(gem_entry)
          next if known_dev_tool?(gem_entry.name)
          next if gem_used?(gem_entry)

          detail =
            if gem_entry.development_group?
              "no usage found in code (group :development / :test)"
            else
              "no require or constant reference was found in the scanned code"
            end

          build_result(
            gem_entry: gem_entry,
            type: :unused,
            severity: gem_entry.development_group? ? :warning : :danger,
            detail: detail
          )
        end
      end

      private

      def known_dev_tool?(gem_name)
        KNOWN_DEV_TOOLS.include?(gem_name) || gem_name.match?(DEV_TOOL_FAMILIES)
      end

      # Gem metadata may require downloading the package, so it is consulted last.
      def gem_used?(gem_entry)
        code_snapshot.require_used?(require_candidates(gem_entry)) ||
          code_snapshot.dependency_used?(gem_entry.name) ||
          code_snapshot.mentioned?(gem_entry.name) ||
          code_snapshot.constant_used?(constant_candidates(gem_entry)) ||
          autoloaded_gem?(gem_entry)
      end
    end
  end
end
