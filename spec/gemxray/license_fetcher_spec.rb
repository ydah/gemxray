# frozen_string_literal: true

RSpec.describe GemXray::LicenseFetcher do
  let(:api_url) { "https://rubygems.org/api/v1/gems/some_gem.json" }

  def stub_installed(version:, licenses:)
    spec = instance_double(Gem::Specification, version: Gem::Version.new(version), licenses: licenses, homepage: nil)
    allow(Gem::Specification).to receive_messages(find_all_by_name: [spec], find_by_name: spec)
  end

  it "prefers the installed gem" do
    stub_installed(version: "1.5", licenses: ["MIT"])

    result = described_class.new(http: FakeHttp.new).fetch("some_gem", version: ">= 1.0, < 2")

    expect(result).to have_attributes(licenses: ["MIT"], source: :local, version: "1.5")
  end

  it "falls back to RubyGems.org when no installed version matches" do
    stub_installed(version: "1.5", licenses: ["MIT"])
    http = FakeHttp.new(api_url => { "version" => "2.0", "licenses" => ["Apache-2.0"] })

    result = described_class.new(http: http).fetch("some_gem", version: "2.0")

    expect(result).to have_attributes(licenses: ["Apache-2.0"], source: :rubygems)
  end

  it "asks for the license of the exact version" do
    http = FakeHttp.new(
      "https://rubygems.org/api/v2/rubygems/some_gem/versions/1.0.json" => { "version" => "1.0", "licenses" => ["GPL-3.0"] },
      api_url => { "version" => "2.0", "licenses" => ["MIT"] }
    )

    result = described_class.new(http: http).fetch("some_gem", version: "1.0")

    expect(result).to have_attributes(licenses: ["GPL-3.0"], version: "1.0")
  end

  it "does not look up gems from other sources on RubyGems.org" do
    http = FakeHttp.new(api_url => { "version" => "2.0", "licenses" => ["MIT"] })

    result = described_class.new(http: http).fetch("some_gem", version: "2.0", published: false)

    expect(result).to have_attributes(licenses: [], source: :unknown)
    expect(http.requests).to be_empty
  end

  it "reports an unknown license when nothing is found" do
    result = described_class.new(http: FakeHttp.new).fetch("some_gem")

    expect(result).to have_attributes(licenses: [], source: :unknown)
  end

  it "drops blank licenses" do
    stub_installed(version: "1.0", licenses: [nil, "", "MIT"])

    expect(described_class.new(http: FakeHttp.new).fetch("some_gem").licenses).to eq(["MIT"])
  end
end
