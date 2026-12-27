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
end
