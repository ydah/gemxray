# frozen_string_literal: true

RSpec.describe GemXray::DeprecatedGemFetcher do
  let(:index_url) { "https://index.rubygems.org/info/old_gem" }
  let(:index) { "---\n1.0.0 |checksum:abc\n1.1.0-x86_64-linux rack:>= 1|checksum:def\n" }

  def fetch(http, version:, **options)
    described_class.new(check_readme: false, http: http).fetch("old_gem", version: version, **options)
  end

  it "treats a version that left the compact index as yanked" do
    http = FakeHttp.new(index_url => index)

    expect(fetch(http, version: "1.0.5").yanked).to be true
    expect(fetch(http, version: "1.0.0").yanked).to be false
    expect(fetch(http, version: "1.1.0").yanked).to be false
  end

  it "does not call a version yanked without evidence" do
    http = FakeHttp.new(index_url => index)

    expect(fetch(http, version: "1.0.5", published: false).yanked).to be false
    expect(fetch(http, version: nil).yanked).to be false
    expect(fetch(FakeHttp.new, version: "1.0.5").yanked).to be false
  end

  it "reads the post-install message of the installed version" do
    spec = instance_double(Gem::Specification, version: Gem::Version.new("1.0.0"),
                                               post_install_message: "This gem is deprecated. Use new_gem instead.")
    allow(Gem::Specification).to receive(:find_all_by_name).with("old_gem").and_return([spec])

    expect(fetch(FakeHttp.new, version: "1.0.0").post_install_deprecated?).to be true
    expect(fetch(FakeHttp.new, version: "2.0.0").post_install_deprecated?).to be false
  end

  it "looks for a deprecation notice in the repository README" do
    readme_url = "https://raw.githubusercontent.com/example/old_gem/HEAD/README.rdoc"
    http = FakeHttp.new(
      "https://rubygems.org/api/v1/gems/old_gem.json" => { "source_code_uri" => "https://github.com/example/old_gem" },
      readme_url => "= old_gem\n\nThis gem is deprecated. Use new_gem instead.\n"
    )

    result = described_class.new(http: http).fetch("old_gem")

    expect(result).to have_attributes(readme_notice: "This gem is deprecated. Use new_gem instead.", readme_url: readme_url)
    expect(result).to be_deprecated
  end

  it "does not look up gems from other sources, because the same name may be someone else's gem" do
    http = FakeHttp.new

    expect(described_class.new(http: http).fetch("old_gem", version: "1.0.0", published: false)).not_to be_deprecated
    expect(http.requests).to eq([])
  end

  def notice_in(readme)
    http = FakeHttp.new(
      "https://rubygems.org/api/v1/gems/old_gem.json" => { "source_code_uri" => "https://github.com/example/old_gem" },
      "https://raw.githubusercontent.com/example/old_gem/HEAD/README.md" => readme
    )
    described_class.new(http: http).fetch("old_gem").readme_notice
  end

  it "understands the ways in which authors end a project" do
    expect(notice_in("## Ruby Sass Has Reached End-of-Life\n\nRuby Sass ...")).to eq("Ruby Sass Has Reached End-of-Life")
    expect(notice_in("# [Why I'm no longer updating this repository](https://example.com/why)\n")).to eq("Why I'm no longer updating this repository")
    expect(notice_in("# old\n\n⚠️**STATUS**: This project is now archived. See [this issue](https://example.com).\n"))
      .to eq("STATUS: This project is now archived. See this issue.")
    expect(notice_in("# ⚠️ Old\n\n**This library is not actively maintained.**\n")).to eq("This library is not actively maintained.")
    expect(notice_in("# old\n\nText\n\n## ⚠️ DEPRECATION WARNING ⚠️\n\n`old` will not be updated.\n")).to eq("DEPRECATION WARNING ⚠️")
    expect(notice_in("# Old\n\n**The `old_gem` gem is deprecated. Use `new_gem`.**\n")).to eq("The old_gem gem is deprecated. Use new_gem.")
    expect(notice_in("# Old\n\n**Note**: [Old Gem should be considered obsolete](https://example.com)\n"))
      .to eq("Note: Old Gem should be considered obsolete")
    expect(notice_in(%(<h1 align="center">old (DEPRECATED)</h1>\n\nText\n))).to eq("old (DEPRECATED)")
    expect(notice_in("# Old\n\n**[This gem is deprecated]**. See [the guide][1].\n")).to eq("This gem is deprecated. See the guide.")
    expect(notice_in("# Old\n\nThis gem is deprecated.<br/> See <https://example.com>.\n")).to eq("This gem is deprecated. See <https://example.com>.")
    expect(notice_in("# Old\n\n> ### This gem is retired\n")).to eq("This gem is retired")
    expect(notice_in("# Old\n\n> This project/repo is currently unmaintained.\n")).to eq("This project/repo is currently unmaintained.")
  end

  it "does not mistake other uses of these words for the end of the gem" do
    [
      "# Deprecation Toolkit\n\n## Deprecation policy\n",
      "# old\n\nThis version of rack is no longer supported.\n",
      "# old\n\nRuby 3.0 is end-of-life.\n\n### Deprecated in 0.9.0\n\n## End-of-life Rubies\n",
      "# old\n\nIt replaces `other`, which is no longer maintained.\n",
      "# old\n\nSupport for old_gem is deprecated in Rails.\n\nold_gem 1.x is no longer supported.\n",
      "# old\n\nThe old_gem-extras gem is deprecated.\n"
    ].each { |readme| expect(notice_in(readme)).to be_nil }
  end
end
