# frozen_string_literal: true

RSpec.describe "Reference Guide" do
  def chapter(name)
    File.read(File.expand_path("../docs/reference/#{name}.md", __dir__))
  end

  it "describes every option" do
    options = %w[scan clean pr why licenses init].flat_map do |command|
      out = StringIO.new
      GemXray::CLI.start([command, "--help"], out: out)
      out.string.scan(/--(?:\[no-\])?([a-z-]+)/).flatten
    end

    expect(options.uniq.reject { |option| chapter("commands").include?("`--#{option}") || chapter("commands").include?("--#{option} ") }).to eq([])
  end

  it "only uses options and names that exist in its examples" do
    help = Hash.new do |all, command|
      GemXray::CLI.start([command, "--help"], out: out = StringIO.new)
      all[command] = out.string
    end
    examples = Dir[File.expand_path("../{README.md,docs/index.html,docs/reference/*.md}", __dir__)].flat_map do |path|
      File.read(path).scan(/\bgemxray (scan|clean|pr|why|licenses|init)\b([^`<|\n]*)/)
    end
    wrong = examples.reject do |command, arguments|
      options = arguments.scan(/--([a-z-]+)/).flatten.all? { |name| help[command].match?(/--(?:#{name}|\[no-\]#{name.delete_prefix('no-')})\b/) }
      options && arguments.scan(/--(only|format) (\S+)/).all? do |option, values|
        known = help[command][/--#{option} .*\((.+)\)/, 1].split(/, ?/)
        (values.split(",") - known).empty?
      end
    end

    expect(examples.size).to be > 50
    expect(wrong).to eq([])
  end

  it "describes every setting" do
    settings = GemXray::Config::DEFAULTS.flat_map { |key, value| value.is_a?(Hash) && value.any? ? value.keys : [key] }

    expect(settings.uniq.reject { |setting| chapter("configuration").include?("| `#{setting}` |") }).to eq([])
  end

  it "agrees with the README about the settings" do
    settings = GemXray::Config::DEFAULTS.flat_map { |key, value| value.is_a?(Hash) && value.any? ? value.keys.map { |name| "#{key}.#{name}" } : [key.to_s] }
    readme = File.read(File.expand_path("../README.md", __dir__))

    expect(settings.reject { |setting| readme.include?("| `#{setting}` |") }).to eq([])
  end

  it "describes every analyzer" do
    expect(GemXray::Scanner::ANALYZERS.keys.reject { |name| chapter("analyzers").include?("\n## #{name}\n") }).to eq([])
  end

  it "lists every command and analyzer in the tables of the README" do
    readme = File.read(File.expand_path("../README.md", __dir__))

    expect((GemXray::CLI::COMMANDS + GemXray::Scanner::ANALYZERS.keys).reject { |name| readme.include?("\n| `#{name}` |") }).to eq([])
  end
end
