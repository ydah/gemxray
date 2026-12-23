# frozen_string_literal: true

module GemXray
  module Analyzers
    class Base
      AUTOLOADED_GEMS = %w[
        bootsnap devise sidekiq sidekiq-cron delayed_job_active_record good_job
        letter_opener_web rack-mini-profiler spring sprockets-rails turbo-rails
        stimulus-rails importmap-rails propshaft web-console solid_queue
        solid_cache solid_cable tzinfo-data
      ].freeze

      CONCURRENCY = 8

      # Reasons why the results may be incomplete.
      attr_reader :warnings

      def initialize(config:, gemfile_parser:, code_snapshot: nil, dependency_resolver: nil, stdgems_client: nil,
                     rails_knowledge: nil, gem_metadata_resolver: GemMetadataResolver.new, http: HttpClient.new)
        @config = config
        @gemfile_parser = gemfile_parser
        @code_snapshot = code_snapshot
        @dependency_resolver = dependency_resolver
        @stdgems_client = stdgems_client
        @rails_knowledge = rails_knowledge
        @gem_metadata_resolver = gem_metadata_resolver
        @http = http
        @warnings = []
      end

      private

      attr_reader :config, :gemfile_parser, :code_snapshot, :dependency_resolver, :stdgems_client, :rails_knowledge,
                  :gem_metadata_resolver, :http

      def skipped?(gem_entry)
        config.whitelisted?(gem_entry.name) || config.ignore_gem?(gem_entry.name)
      end

      # Lookups mostly wait for the network, so they overlap while the results keep the order of +items+.
      def concurrent_filter_map(items)
        queue = Queue.new
        items.each_with_index { |item, index| queue << [item, index] }
        queue.close
        results = Array.new(items.length)
        workers = Array.new([CONCURRENCY, items.length].min) do
          Thread.new do
            Thread.current.report_on_exception = false
            while (item, index = queue.pop)
              results[index] = yield item
            end
          end
        end
        workers.each(&:join)
        results.compact
      end

      def exact_version(value)
        operator, version = Gem::Requirement.new(value.to_s).requirements.first
        version if operator == "="
      rescue Gem::Requirement::BadRequirementError
        nil
      end

      def resolved_version_for(gem_entry)
        gemfile_parser.resolved_version(gem_entry.name) || exact_version(gem_entry.version)
      end

      def build_result(gem_entry:, type:, severity:, detail:, suggestion: nil)
        Result.new(
          gem_name: gem_entry.name,
          gemfile_line: gem_entry.line_number,
          gemfile_end_line: gem_entry.end_line,
          gemfile_group: gem_entry.gemfile_group,
          suggestion: suggestion,
          reasons: [Result::Reason.new(type: type, detail: detail, severity: severity)],
          severity: severity
        )
      end

      def require_candidates(gem_entry)
        gem_entry.require_names.uniq
      end

      def constant_candidates(gem_entry)
        gem_metadata_resolver.constant_candidates_for(gem_entry.name, version_requirement: gem_entry.version)
      end

      def autoloaded_gem?(gem_entry)
        return true if AUTOLOADED_GEMS.include?(gem_entry.name)

        gem_metadata_resolver.railtie?(gem_entry.name, version_requirement: gem_entry.version)
      end
    end
  end
end
