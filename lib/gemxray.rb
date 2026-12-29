# frozen_string_literal: true

require "pathname"
require "time"

module GemXray
  class Error < StandardError; end
end

require_relative "gemxray/version"
require_relative "gemxray/gem_entry"
require_relative "gemxray/cache"
require_relative "gemxray/config"
require_relative "gemxray/result"
require_relative "gemxray/report"
require_relative "gemxray/gemfile_source_parser"
require_relative "gemxray/gemfile_parser"
require_relative "gemxray/changed_gems"
require_relative "gemxray/dependency_resolver"
require_relative "gemxray/code_scanner"
require_relative "gemxray/asset_references"
require_relative "gemxray/github_source"
require_relative "gemxray/gem_metadata_resolver"
require_relative "gemxray/stdgems_client"
require_relative "gemxray/rails_knowledge"
require_relative "gemxray/end_of_life"
require_relative "gemxray/http_client"
require_relative "gemxray/concurrent"
require_relative "gemxray/license_fetcher"
require_relative "gemxray/license_file"
require_relative "gemxray/license_matcher"
require_relative "gemxray/published_gems"
require_relative "gemxray/repository_finder"
require_relative "gemxray/archive_checker"
require_relative "gemxray/security_advisory_fetcher"
require_relative "gemxray/deprecated_gem_fetcher"
require_relative "gemxray/upgrade_limits"
require_relative "gemxray/unmaintained_checker"
require_relative "gemxray/analyzers/base"
require_relative "gemxray/analyzers/loaded_libraries"
require_relative "gemxray/analyzers/production_code"
require_relative "gemxray/analyzers/unlisted_gems"
require_relative "gemxray/analyzers/unused_analyzer"
require_relative "gemxray/analyzers/redundant_analyzer"
require_relative "gemxray/analyzers/version_analyzer"
require_relative "gemxray/analyzers/missing_analyzer"
require_relative "gemxray/analyzers/license_analyzer"
require_relative "gemxray/analyzers/archive_analyzer"
require_relative "gemxray/analyzers/security_analyzer"
require_relative "gemxray/analyzers/deprecated_analyzer"
require_relative "gemxray/analyzers/unmaintained_analyzer"
require_relative "gemxray/usage_finder"
require_relative "gemxray/scanner"
require_relative "gemxray/formatters/terminal"
require_relative "gemxray/formatters/json"
require_relative "gemxray/formatters/yaml"
require_relative "gemxray/formatters/github"
require_relative "gemxray/formatters/markdown"
require_relative "gemxray/formatters/sarif"
require_relative "gemxray/formatters/gitlab"
require_relative "gemxray/formatters/junit"
require_relative "gemxray/formatters/overrides"
require_relative "gemxray/formatters/why"
require_relative "gemxray/formatters/cyclonedx"
require_relative "gemxray/editors/gemfile_editor"
require_relative "gemxray/editors/github_api_client"
require_relative "gemxray/editors/github_pr"
require_relative "gemxray/cli"

module GemXray
  # " (did you mean scan?)", or an empty string when no word is similar.
  def self.suggestion(word, dictionary, prefix = "")
    similar = DidYouMean::SpellChecker.new(dictionary: dictionary).correct(word).first if defined?(DidYouMean)
    similar ? " (did you mean #{prefix}#{similar}?)" : ""
  end

  # As short as possible: "../Gemfile" in a subdirectory of the project.
  def self.display_path(path)
    [Pathname(path).relative_path_from(Pathname.pwd).to_s, path].min_by(&:length)
  rescue ArgumentError
    # Another drive on Windows, or a path that is relative already.
    path
  end

  # What commands of Bundler need to use this Gemfile.
  # Bundler only finds the closest Gemfile with the usual name in the current directory or above.
  def self.gemfile_option(path)
    names = %w[Gemfile gems.rb]
    closest = Pathname.pwd.realpath.ascend.find { |directory| names.any? { |name| directory.join(name).file? } }
    found = names.include?(File.basename(path)) && closest == Pathname(path).dirname.realpath
    shown = display_path(path)
    # Unlike single quotes, these also work on Windows.
    shown = %("#{shown.gsub(/["$`\\]/) { |character| "\\#{character}" }}") if shown.match?(%r{[^\p{Alnum}_./:@%+,=~-]})
    " --gemfile #{shown}" unless found
  end

  # "user:password@" in a URL. A password can contain "@" itself.
  CREDENTIALS_PATTERN = %r{(?<=://)[^/\s"']+@}.freeze

  # People paste the output into issues, and CI keeps it in logs.
  def self.without_passwords(text)
    text.scrub.gsub(CREDENTIALS_PATTERN, "***@")
  end

  # Text from elsewhere, such as a README, must neither control the terminal nor start a line, where GitHub Actions looks for commands.
  def self.plain(text)
    text.encode("utf-8", invalid: :replace, undef: :replace).scrub.gsub(/[[:cntrl:]\u2028-\u202E\u2066-\u2069]+/, " ")
  end

  def self.root
    File.expand_path("..", __dir__)
  end
end
