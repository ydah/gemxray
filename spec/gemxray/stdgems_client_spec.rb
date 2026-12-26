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
end
