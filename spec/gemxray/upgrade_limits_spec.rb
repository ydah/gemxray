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

  def fix_for(platforms = ["ruby"], version: "1.0.0", older: false, **targets)
    described_class.new(http: http, **targets).fix_for("some_gem", version, platforms, "3.3", older: older).to_a.compact.join(" ")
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
    expect(limits.fix_for("some_gem", "1.0.0", platforms, "3.3").version.to_s).to eq("1.3.0")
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
    expect(%w[8.0 9.0].map { |rails| described_class.new(http: FakeHttp.new("https://index.rubygems.org/info/rails" => lines), rails: rails).unknown_rails? })
      .to eq([false, true])
  end

  it "knows that a gem can rule out what the new Rails needs itself" do
    pages = { "rails" => "8.0.4 actionpack:= 8.0.4,rack:>= 2|checksum:a", "actionpack" => "8.0.4 testing:~> 2.2,thor:>= 0|checksum:b",
              "testing" => %w[1.0.9 2.0.0 2.2.0].map { |version| "#{version} |checksum:#{version}" }.join("\n"),
              "query" => "3.0.0 railties:< 5|checksum:a\n4.0.0 testing:~> 1.0,thor:>= 0|checksum:b\n4.1.0 testing:< 2.1|checksum:c\n4.2.0 testing:< 3&>= 1|checksum:d" }
    http = FakeHttp.new(pages.transform_keys { |name| "https://index.rubygems.org/info/#{name}" })
    query = lambda do |rails_gems, requirement|
      limits = described_class.new(http: http, rails: "8.0", rails_gems: rails_gems)
      edge = GemXray::GemfileParser::DependencyEdge.new(name: "testing", requirement: Gem::Requirement.new(requirement))
      [limits.limits_of("query", "4.0.0", [edge], ["ruby"], published: true).map(&:to_a), limits.fix_for("query", "3.0.0", ["ruby"], "3.3").version.to_s]
    end

    expect(query.call(%w[rails actionpack], "~> 1.0")).to eq([[["testing ~> 1.0", "Rails 8.0", false]], "4.2.0"])
    expect(query.call(%w[rails actionpack], ">= 1")).to eq([[], "4.2.0"])
    expect(query.call([], "~> 1.0")).to eq([[], "4.0.0"])
  end

  it "names a version that needs a newer Ruby than the project has" do
    expect(fix_for(rails: "8.1")).to eq("newer_ruby 1.2.0 >= 3.4")
    expect(fix_for(rails: "8.1", ruby: "3.3")).to eq("newer_ruby 1.2.0 >= 3.4")
    expect(fix_for(rails: "8.1", ruby: "3.3", version: "1.3.0")).to eq("none")
  end

  it "finds the newest older version for a step back" do
    expect(fix_for(version: "1.3.0", ruby: "3.3", older: true)).to eq("older 1.1.0")
    expect(fix_for(version: "1.3.0", ruby: "3.3")).to eq("none")
  end

  it "knows that Ruby needs other builds on Windows since 3.1" do
    index = "1.0.0-x64-mingw32 |checksum:a,ruby:< 3.1.dev\n1.0.0 |checksum:b\n1.1.0 |checksum:c\n"
    fix = lambda do |lines, ruby|
      limits = described_class.new(http: FakeHttp.new("https://index.rubygems.org/info/some_gem" => lines), ruby: ruby)
      limits.fix_for("some_gem", "1.0.0", ["x64-mingw32"], "3.0").to_a.compact.join(" ")
    end

    expect(%w[3.1 3.3].map { |ruby| fix.call("#{index}1.1.0-x64-mingw-ucrt |checksum:d,ruby:>= 3.1\n", ruby) }).to eq(["windows 1.1.0"] * 2)
    expect(fix.call("1.0.0-x64-mingw32 |checksum:a,ruby:< 3.0\n1.1.0 |checksum:c\n1.1.0-x64-mingw-ucrt |checksum:d\n", "3.0")).to start_with("source 1.1.0")
    # Nobody has to wait for a build of a gem that has none anymore.
    expect(fix.call(index, "3.3")).to eq("newest_source 1.1.0")
  end

  it "finds the lowest version that allows the upgrade" do
    expect(fix_for(rails: "8.0")).to eq("update 1.1.0")
    expect(fix_for(rails: "8.1", ruby: "3.4")).to eq("update 1.2.0")
    expect(fix_for(%w[x86_64-linux], ruby: "4.0")).to eq("update 1.3.0")
    # Only sources allow this one, and the newest has the best chance.
    expect(fix_for(%w[x86_64-linux], ruby: "4.1")).to eq("source 1.3.0")
    expect(described_class.new(http: FakeHttp.new, rails: "8.0").fix_for("some_gem", "1.0.0", ["ruby"], "3.3").kind).to eq(:unknown)
  end

  it "finds the newer versions that allow another version of a dependency" do
    limits = described_class.new(http: http)
    allowing = lambda do |after, railties, ruby|
      limits.versions_allowing("some_gem", Gem::Version.new(after), ["railties"], [Gem::Version.new(railties)], ruby).uniq.map(&:to_s)
    end

    expect(allowing.call("1.0.0", "8.0.1", "3.4")).to eq(["1.1.0", "1.2.0", "1.3.0"])
    expect(allowing.call("1.1.0", "7.0.8", "3.4")).to eq(["1.2.0", "1.3.0"])
    expect(allowing.call("1.0.0", "8.0.1", "3.3")).to eq(["1.1.0"])
    expect(allowing.call("1.0.0", "8.1.0", "3.3")).to be_empty
  end
end
