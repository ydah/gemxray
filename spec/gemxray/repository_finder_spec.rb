# frozen_string_literal: true

RSpec.describe GemXray::RepositoryFinder do
  let(:api_url) { "https://rubygems.org/api/v1/gems/my_gem.json" }

  def find(overrides: {}, http: FakeHttp.new)
    described_class.new(overrides: overrides, http: http).find("my_gem")
  end

  it "accepts overrides as owner/repo or as a URL" do
    expect(find(overrides: { "my_gem" => "owner/repo" })).to eq("owner/repo")
    expect(find(overrides: { my_gem: "https://github.com/foo/bar.git" })).to eq("foo/bar")
  end

  it "keeps dots and drops trailing paths in repository names" do
    http = FakeHttp.new(api_url => { "source_code_uri" => "https://github.com/owner/repo.rb/tree/v1.0" })

    expect(find(http: http)).to eq("owner/repo.rb")
  end

  it "tells GitHub repositories from other addresses" do
    found = ->(url) { find(http: FakeHttp.new(api_url => { "source_code_uri" => url })) }

    expect(found.call("git@github.com:foo/bar.git")).to eq("foo/bar")
    expect(found.call("https://www.github.com/foo/bar")).to eq("foo/bar")
    expect(found.call("https://gist.github.com/foo/123abc")).to be_nil
    expect(found.call("https://mygithub.com/foo/bar")).to be_nil
  end

  it "does not look up gems from other sources on RubyGems.org" do
    http = FakeHttp.new(api_url => { "source_code_uri" => "https://github.com/someone/else" })

    expect(described_class.new(http: http).find("my_gem", published: false)).to be_nil
    expect(http.requests).to be_empty
  end

  it "uses the installed gem before asking RubyGems.org" do
    spec = instance_double(Gem::Specification, homepage: "https://example.com",
                                               metadata: { "source_code_uri" => "https://github.com/local/gem" })
    allow(Gem::Specification).to receive(:find_all_by_name).with("my_gem").and_return([spec])
    http = FakeHttp.new

    expect(find(http: http)).to eq("local/gem")
    expect(http.requests).to be_empty
  end

  it "returns nil when no GitHub repository is known" do
    expect(find(http: FakeHttp.new(api_url => { "homepage_uri" => "https://example.com" }))).to be_nil
    expect(find).to be_nil
  end

  it "knows when any version was released last" do
    http = FakeHttp.new("https://index.rubygems.org/info/some_gem" => <<~INDEX)
      ---
      2.0.0 rack:>= 1|checksum:abc,created_at:2026-01-02T03:04:05Z
      1.9.1 |checksum:def,created_at:2026-05-01T00:00:00Z
    INDEX
    finder = described_class.new(http: http)

    expect(finder.last_release_at("some_gem")).to eq(Time.utc(2026, 5, 1))
    expect(finder.last_release_at("other_gem")).to be_nil
    expect(finder.last_release_at("some_gem", published: false)).to be_nil
  end
end
