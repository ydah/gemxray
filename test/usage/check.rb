# frozen_string_literal: true

# Checks that gemxray recognizes typical uses of several hundred real gems. It downloads the gems, so it is not a part of the
# specs. Run it after changes to the detection of unused gems: "bundle exec rake usage"
#
# Every directory is a project that uses the gems in its gems.txt. A comment there marks the gems that gemxray
# - does not recognize ("not recognized"),
# - never reports, because Rails or a tool loads them ("loaded by itself"), and
# - has to report when nothing loads their JavaScript, CSS, or images ("only assets").
#
# The gems in without_traces.txt work without any code, or may do so. "clean --auto-fix" must not remove them.
require "fileutils"
require "gemxray"
require "tmpdir"

def findings(names, project = nil)
  Dir.mktmpdir do |directory|
    project ? FileUtils.cp_r("#{project}/.", directory) : File.write(File.join(directory, "app.rb"), "puts 1\n")
    gemfile = File.join(directory, "Gemfile")
    File.write(gemfile, %(source "https://rubygems.org"\n) + names.map { |name| %(gem "#{name}"\n) }.join)
    config = GemXray::Config.load(gemfile_path: gemfile, only: ["unused"], ruby_version: RUBY_VERSION)
    report = GemXray::Scanner.new(config).run
    warn(*report.warnings)
    report.results
  end
end

def compare(title, expected, actual)
  passed = expected.sort == actual.sort
  puts "#{title}: #{passed ? 'ok' : "unexpectedly reported: #{actual - expected}, unexpectedly missing: #{expected - actual}"}"
  passed
end

passed = Dir[File.join(__dir__, "*/gems.txt")].sort.flat_map do |list|
  project = File.dirname(list)
  marks = File.readlines(list, chomp: true).to_h { |line| line.split(" # ", 2).then { |name, mark| [name, mark] } }
  marked = ->(text) { marks.select { |_name, mark| mark == text }.keys }
  only_assets = marked.call("only assets")
  title = "#{File.basename(project)} (#{marks.length} gems)"
  results = [compare(title, marked.call("not recognized"), findings(marks.keys, project).map(&:gem_name))]
  results << compare("#{title} without code", only_assets, findings(only_assets).map(&:gem_name)) if only_assets.any?
  results << compare("#{title} without code", marks.keys - marked.call("loaded by itself"), findings(marks.keys).map(&:gem_name)) if title.start_with?("libraries")
  results
end
without_traces = File.readlines(File.join(__dir__, "without_traces.txt"), chomp: true)
dangers = findings(without_traces).select { |result| result.severity == :danger }.map(&:gem_name)
passed << compare("without traces (#{without_traces.length} gems)", [], dangers)
abort "Some gems were judged differently." unless passed.all?
