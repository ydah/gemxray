# frozen_string_literal: true

module GemXray
  class Report
    UPDATE_PATTERN = /(bundle update(?: --gemfile (?:"(?:\\.|[^"\\])*"|\S+))? --conservative) ((?:(?!reduces )[\w.-]+ ?)+)/.freeze

    ADD_PATTERN = /\(bundle add ([\w.-]+)\)/.freeze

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

    # A single line for all gems with fixes that the Gemfile and the other gems allow.
    def update_command
      combined_command(results.reject { |result| result.reasons.any? && result.reasons.all? { |reason| reason.type == :upgrade_blocked } })
    end

    # The same for the gems that can get ready for another version of Ruby or Rails.
    def upgrade_command
      combined_command(results.select { |result| result.reasons.any? { |reason| reason.type == :upgrade_blocked } })
    end

    # The same for the gems that the Gemfile lacks, but not for those that another gem installs so far.
    def add_command
      needed = results.select { |result| result.reasons.any? { |reason| reason.type == :missing && reason.severity != :info } }
      names = needed.filter_map { |result| result.advice.to_s[ADD_PATTERN, 1] }.uniq.sort
      "bundle add #{names.join(' ')}" if names.length > 1
    end

    # The gems whose versions the Gemfile has to change or limit for the other fixes. A few of them often hold back many.
    def held_back_by
      advice = results.select { |result| result.reasons.any? { |reason| reason.type == :security_vulnerability } }.to_h { |result| [result.gem_name, result.advice.to_s] }
      names = advice.map do |gem_name, text|
        own = text.match?(/has to change too: (?:.*, )?the Gemfile \(/) ? [gem_name] : []
        own + text.scan(/the entry of (\S+) in the Gemfile|limit (\S+) in the Gemfile, too|needs (\S+)(?:(?!needs ).)*?, but the Gemfile requires/).flatten.compact
      end
      names.count(&:any?) > 1 ? names.flatten.uniq.sort : []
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

    private

    # Together with others, Bundler can leave Rails at its old version without a word, so Rails goes first.
    def combined_command(results)
      commands = results.flat_map { |result| result.advice.to_s.scan(UPDATE_PATTERN) }
      names = commands.flat_map { |_command, gems| gems.split }.uniq.sort
      return if names.length < 2

      names.partition { |name| UpgradeLimits::RAILS_GEMS.include?(name) }.reject(&:empty?).map { |group| "#{commands.first.first} #{group.join(' ')}" }.join(" && ")
    end
  end
end
