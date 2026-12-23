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
end
