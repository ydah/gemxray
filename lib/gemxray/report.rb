# frozen_string_literal: true

module GemXray
  class Report
    attr_reader :version, :ruby_version, :rails_version, :scanned_at, :results, :warnings

    def initialize(version:, ruby_version:, rails_version:, scanned_at:, results:, warnings: [])
      @version = version
      @ruby_version = ruby_version
      @rails_version = rails_version
      @scanned_at = scanned_at
      @results = results
      @warnings = warnings
    end

    def with_results(results)
      Report.new(version:, ruby_version:, rails_version:, scanned_at:, results:, warnings:)
    end

    def summary
      {
        total: results.length,
        danger: results.count { |result| result.severity == :danger },
        warning: results.count { |result| result.severity == :warning },
        info: results.count { |result| result.severity == :info }
      }
    end

    # A single command for all gems with fixes that the Gemfile and the other gems allow.
    def update_command
      names = results.flat_map { |result| result.advice.to_s.scan(/bundle update --conservative ((?:(?!reduces )[\w.-]+ ?)+)/).flatten }.flat_map(&:split).uniq
      "bundle update --conservative #{names.sort.join(' ')}" if names.length > 1
    end

    def to_h
      {
        version: version,
        ruby_version: ruby_version,
        rails_version: rails_version,
        scanned_at: scanned_at,
        results: results.map(&:to_h),
        summary: summary,
        warnings: warnings
      }
    end
  end
end
