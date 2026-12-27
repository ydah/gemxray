# frozen_string_literal: true

RSpec.describe GemXray::StdgemsClient do
  subject(:client) { described_class.new }

  it "tracks gems that moved from default to bundled" do
    expect(client.default_gems_for("3.3.4")).to include("csv", "json")
    expect(client.bundled_gems_for("3.3.4")).not_to include("csv")
    expect(client.default_gems_for("3.4.0p1")).not_to include("csv")
    expect(client.bundled_gems_for("3.4.0p1")).to include("csv")
  end

  it "leaves out default gems that a later Ruby only bundles" do
    expect(client.lasting_default_gems_for("3.3.4")).to include("json")
    expect(client.lasting_default_gems_for("3.3.4")).not_to include("csv", "ostruct")
  end

  it "leaves out default gems that a later Ruby drops, but keeps those that became part of the core" do
    expect(client.lasting_default_gems_for("3.4.1")).to include("set", "pathname")
    expect(client.lasting_default_gems_for("4.0.1")).to include("set", "pathname", "io-wait")
    expect(client.lasting_default_gems_for("4.1.0")).to include("set", "pathname", "io-wait")
    expect(client.lasting_default_gems_for("3.4.1")).not_to include("cgi")
    expect(client.dropped_gems_for("3.4.1")).not_to include("cgi")
    expect(client.dropped_gems_for("4.0.1")).to include("cgi")
  end

  it "knows what changed in Ruby 4.1" do
    expect(client.default_gems_for("4.0.1")).to include("prism", "tsort")
    expect(client.lasting_default_gems_for("4.0.1")).not_to include("prism", "tsort")
    expect(client.bundled_gems_for("4.1.0")).to include("prism", "tsort", "win32-registry")
    expect(client.bundled_gems_for("4.1.0") & client.dropped_gems_for("4.1.0")).to be_empty
    expect(client.dropped_gems_for("4.1.0")).to include("cgi", "net-ftp", "net-pop")
  end

  it "uses the latest known list for newer Rubies and claims nothing for older ones" do
    expect(client.bundled_gems_for("99.0")).to eq(client.bundled_gems_for("4.1"))
    expect(client.default_gems_for("2.5.0")).to eq([])
  end

  it "agrees with the Ruby that runs the specs" do
    skip "The lists name the gems for Linux and macOS" if Gem.win_platform?
    lists = YAML.safe_load(File.read(File.join(GemXray.root, "data", "ruby_gems.yml")))
    version = RUBY_VERSION[/\d+\.\d+/]
    skip "Ruby #{RUBY_VERSION} is newer than the lists" unless lists["default"].key?(version)

    names = ->(directory) { Dir["#{directory}/*.gemspec"].map { |path| File.basename(path, ".gemspec")[/\A.+?(?=-\d)/] }.uniq }
    others = %w[rubygems win32-registry win32ole]

    core = lists["core"].fetch(version, [])
    expect(client.default_gems_for(RUBY_VERSION) - others - core).to match_array(names.call(Gem.default_specifications_dir))
    expect(core.select { |name| Gem::Specification.any? { |spec| spec.name == name && spec.default_gem? } }).to be_empty
    core.each { |name| expect { require name.tr("-", "/") }.not_to raise_error }
    expect(client.bundled_gems_for(RUBY_VERSION) - others - names.call("#{Gem.default_dir}/specifications")).to be_empty
  end
end
