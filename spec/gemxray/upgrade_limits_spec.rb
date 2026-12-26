# frozen_string_literal: true

RSpec.describe GemXray::UpgradeLimits do
  let(:index) do
    <<~INDEX
      ---
      1.0.0 railties:< 8&>= 6.0,rack:>= 2|checksum:a,ruby:>= 3.0
      1.0.0-x86_64-linux railties:< 8&>= 6.0,rack:>= 2|checksum:b,ruby:< 3.5.dev&>= 3.0
      1.1.0 railties:< 8.1&>= 6.0|checksum:c,ruby:>= 3.0
      1.1.0-x86_64-linux railties:< 8.1&>= 6.0|checksum:d,ruby:< 3.5.dev&>= 3.0
      1.2.0.beta |checksum:e
      1.2.0 |checksum:f,ruby:>= 3.4
      1.3.0 |checksum:g,ruby:>= 3.4
      1.3.0-x86_64-linux-gnu |checksum:h,ruby:< 4.1.dev&>= 3.4
    INDEX
  end
  let(:http) { FakeHttp.new("https://index.rubygems.org/info/some_gem" => index) }
  let(:railties) { [GemXray::GemfileParser::DependencyEdge.new(name: "railties", requirement: Gem::Requirement.new(">= 6.0", "< 8"))] }

  def limits_of(platforms = ["ruby"], dependencies = [], name: "some_gem", published: true, **targets)
    described_class.new(http: http, **targets).limits_of(name, "1.0.0", dependencies, platforms, published: published).map(&:to_a)
  end

  def allowing_version(platforms = ["ruby"], version: "1.0.0", older: false, **targets)
    described_class.new(http: http, **targets).allowing_version("some_gem", version, platforms, "3.3", older: older).to_s
  end

  it "finds what the locked builds of a gem rule out" do
    expect(limits_of(ruby: "4.0")).to be_empty
    expect(limits_of(%w[x86_64-linux], ruby: "3.4")).to be_empty
    expect(limits_of(%w[x86_64-linux], ruby: "4.0")).to eq([["Ruby >= 3.0, < 3.5.dev", "Ruby 4.0", false]])
    expect(limits_of(%w[x86_64-linux ruby], ruby: "4.0")).to be_empty
    expect(limits_of(%w[x86_64-linux], ruby: "4.0", published: false)).to be_empty
    expect(limits_of(["ruby"], railties, rails: "7.2")).to be_empty
    expect(limits_of(["ruby"], railties, rails: "8.0", published: false)).to eq([["railties >= 6.0, < 8", "Rails 8.0", false]])
    expect(limits_of(["ruby"], railties, rails: "5.2")).to eq([["railties >= 6.0, < 8", "Rails 5.2", true]])
    expect(limits_of(["ruby"], railties, name: "rails", rails: "8.0")).to be_empty
  end

  it "takes a version without its last part for all of its releases" do
    edge = ->(text) { [GemXray::GemfileParser::DependencyEdge.new(name: "activerecord", requirement: Gem::Requirement.new(text))] }

    expect(limits_of(["ruby"], edge.call(">= 7.0.4"), rails: "7.0")).to be_empty
    expect(limits_of(["ruby"], edge.call(">= 7.0.4"), rails: "7.0.3").length).to eq(1)
  end

  it "needs a build that allows the version for each platform, or the source" do
    lines = index.sub("1.1.0 rail", "1.0.0-java |checksum:x,ruby:>= 3.0\n1.3.0-java |checksum:y,ruby:>= 3.0\n1.1.0 rail")
    limits = described_class.new(http: FakeHttp.new("https://index.rubygems.org/info/some_gem" => lines), ruby: "4.0")
    platforms = %w[java x86_64-linux]

    expect(limits.limits_of("some_gem", "1.0.0", [], platforms, published: true).map(&:requirement)).to eq(["Ruby >= 3.0, < 3.5.dev"])
    expect(limits.allowing_version("some_gem", "1.0.0", platforms, "3.3").to_s).to eq("1.3.0")
  end

  it "takes a requirement for a single release of the version into account" do
    edge = ->(*text) { [GemXray::GemfileParser::DependencyEdge.new(name: "activerecord", requirement: Gem::Requirement.new(*text))] }

    expect(limits_of(["ruby"], edge.call("= 8.0.1"), rails: "8.0")).to be_empty
    expect(limits_of(["ruby"], edge.call("> 8.0.1", "< 8.0.5"), rails: "8.0")).to be_empty
    expect(limits_of(["ruby"], edge.call("= 8.0.1"), rails: "8.1").length).to eq(1)
  end

  it "tells which Ruby a version of Rails needs" do
    lines = "7.1.0 |checksum:a,ruby:>= 2.7.0\n8.0.1 |checksum:b,ruby:>= 3.2.0\n8.0.0 |checksum:c,ruby:>= 3.2.0\n"
    required = lambda do |rails, project_ruby, **targets|
      described_class.new(http: FakeHttp.new("https://index.rubygems.org/info/rails" => lines), rails: rails, **targets).ruby_for_rails(project_ruby)
    end

    expect(required.call("8.0", "3.1.6")).to eq(">= 3.2.0")
    expect(required.call("8.0.1", "3.4.1", ruby: "3.1")).to eq(">= 3.2.0")
    expect(required.call("8.0", "3.1.6", ruby: "3.4")).to be_nil
    expect(required.call("8.0", "3.2.0")).to be_nil
    expect(required.call("7.1", "3.1.6")).to be_nil
    expect(required.call("9.0", "3.1.6")).to be_nil
  end

  it "names a version that needs a newer Ruby than the project has" do
    find = ->(**targets) { described_class.new(http: http, **targets).version_for_newer_ruby("some_gem", "1.0.0", ["ruby"], "3.3") }

    expect(find.call(rails: "8.1").map(&:to_s)).to eq(["1.2.0", ">= 3.4"])
    expect(find.call(rails: "8.1", ruby: "3.3")).to be_nil
  end

  it "finds the newest older version for a step back" do
    expect(allowing_version(version: "1.3.0", ruby: "3.3", older: true)).to eq("1.1.0")
    expect(allowing_version(version: "1.3.0", ruby: "3.3")).to eq("")
  end

  it "finds the lowest version that allows the upgrade" do
    expect(allowing_version(rails: "8.0")).to eq("1.1.0")
    # 1.2.0 needs a newer Ruby than the project has.
    expect(described_class.new(http: http, rails: "8.1").allowing_version("some_gem", "1.0.0", ["ruby"], "3.3")).to be_nil
    expect(allowing_version(rails: "8.1", ruby: "3.4")).to eq("1.2.0")
    expect(allowing_version(%w[x86_64-linux], ruby: "4.0")).to eq("1.3.0")
    # Only the source of the locked version allows this one.
    expect(allowing_version(%w[x86_64-linux], ruby: "4.1")).to eq("1.0.0")
    expect(described_class.new(http: FakeHttp.new, rails: "8.0").allowing_version("some_gem", "1.0.0", ["ruby"], "3.3")).to eq(:unknown)
  end
end
