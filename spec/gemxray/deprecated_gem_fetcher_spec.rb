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

  it "looks again when the index in the cache may be older than the version" do
    http = FakeHttp.new(index_url => index)
    allow(http).to receive(:refresh).with(index_url).and_return(GemXray::HttpClient::Response.new(code: 200, body: "#{index}1.2.0 |checksum:abc\n"))

    expect(fetch(http, version: "1.2.0").yanked).to be false
    expect(fetch(http, version: "1.0.5").yanked).to be true

    allow(http).to receive(:refresh).with(index_url).and_return(GemXray::HttpClient::Response.new(error: "timeout"))
    expect(fetch(http, version: "1.2.0").yanked).to be false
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

  it "knows which gem replaced another one" do
    fetch = ->(name, **options) { described_class.new(check_readme: false, http: FakeHttp.new({})).fetch(name, **options) }

    expect(fetch.call("factory_girl")).to have_attributes(deprecated?: true, successor: "factory_bot")
    expect(fetch.call("factory_bot")).to have_attributes(deprecated?: false, successor: nil)
    expect(fetch.call("factory_girl", published: false).deprecated?).to be(false)
  end

  it "understands the ways in which authors end a project" do
    expect(notice_in("## Ruby Sass Has Reached End-of-Life\n\nRuby Sass ...")).to eq("Ruby Sass Has Reached End-of-Life")
    expect(notice_in("# [Why I'm no longer updating this repository](https://example.com/why)\n")).to eq("Why I'm no longer updating this repository")
    expect(notice_in("# old\n\n⚠️**STATUS**: This project is now archived. See [this issue](https://example.com).\n"))
      .to eq("STATUS: This project is now archived. See this issue.")
    expect(notice_in("# ⚠️ Old\n\n**This library is not actively maintained.**\n")).to eq("This library is not actively maintained.")
    expect(notice_in("# old\n\nText\n\n## ⚠️ DEPRECATION WARNING ⚠️\n\n`old` will not be updated.\n")).to eq("DEPRECATION WARNING. old will not be updated.")
    expect(notice_in("# Old\n\n**The `old_gem` gem is deprecated. Use `new_gem`.**\n")).to eq("The old_gem gem is deprecated. Use new_gem.")
    expect(notice_in("# Old\n\n**Note**: [Old Gem should be considered obsolete](https://example.com)\n"))
      .to eq("Note: Old Gem should be considered obsolete")
    expect(notice_in(%(<h1 align="center">old (DEPRECATED)</h1>\n\nText\n))).to eq("old (DEPRECATED)")
    expect(notice_in("# Old\n\n**[This gem is deprecated]**. See [the guide][1].\n")).to eq("This gem is deprecated. See the guide.")
    expect(notice_in("# Old\n\nThis gem is deprecated.<br/> See <https://example.com>.\n")).to eq("This gem is deprecated. See <https://example.com>.")
    expect(notice_in("# Old\n\n> ### This gem is retired\n")).to eq("This gem is retired")
    expect(notice_in("# Old\n\n> This project/repo is currently unmaintained.\n")).to eq("This project/repo is currently unmaintained.")
  end

  it "understands other sentences and labels with the same meaning" do
    [
      "This project isn't actively maintained.", "I no longer maintain this gem.", "Note: I'm not actively maintaining or managing this gem any longer.",
      "This gem has been superseded by new_gem.", "This plugin has reached its end of life.", "Old Gem is effectively deprecated.",
      "This gem is no longer maintained in favor of new_gem.", "DEPRECATED: use new_gem.", "Deprecated in favor of new_gem.",
      "This gem is no longer maintained for lack of time.", "This gem has been replaced by a new gem, new_gem.", "This project is no longer maintained on GitHub."
    ].each { |sentence| expect(notice_in("# Old\n\nText.\n\n**#{sentence}**\n")).to eq(sentence) }
    expect(notice_in("# Old\n\nText.\n\n## DEPRECATED\n\nUse new_gem.\n")).to eq("DEPRECATED. Use new_gem.")
    expect(notice_in("[badge]\n\n# old-config 1.2\n\n**DEPRECATED:** use new_gem.\n\n## Options\n")).to eq("DEPRECATED: use new_gem.")
    expect(notice_in("<h1>Old</h1>\n\n# Configuration\n\nDEPRECATED: `--x`, use `--y`.\n")).to be_nil
    expect(notice_in("Old\n===\n\n# Changes in 2.0\n\nDEPRECATED: `--x`, use `--y`.\n")).to be_nil
  end

  it "finds notices in other kinds of headings" do
    expect(notice_in("[badge]\n\nDISCONTINUED\n------------\n\nText\n")).to eq("DISCONTINUED. Text")
    expect(notice_in("# old\n\n### Status: UNMAINTAINED\n\nText\n")).to eq("Status: UNMAINTAINED. Text")
    expect(notice_in("# NOTICE: This gem is out of support as of 2019-03-31\n")).to eq("NOTICE: This gem is out of support as of 2019-03-31")
    expect(notice_in("# Old\n\n**Notice:** Old Gem is no longer supported.\n")).to eq("Notice: Old Gem is no longer supported.")
    expect(notice_in("# old\n\n## NOTICE: End of life\n\nText\n")).to eq("NOTICE: End of life. Text")
    expect(notice_in("# Old Gem is no longer under active development\n")).to eq("Old Gem is no longer under active development")
    expect(notice_in("# Old\n\n**Old Gem was rendered obsolete in Rails 4.2**.\n")).to eq("Old Gem was rendered obsolete in Rails 4.2.")
    expect(notice_in("# old\n\nDiscontinued\n\n---\n\n### Status: stable\n")).to be_nil
  end

  it "shows a notice to the end of its paragraph" do
    expect(notice_in("# Old\n\nThis gem is deprecated in favor of\n[new_gem](https://example.com).\n\nMore text.\n"))
      .to eq("This gem is deprecated in favor of new_gem.")
    expect(notice_in("# Old\r\n\r\n> [!WARNING]\r\n> This gem is deprecated. Use\r\n> new_gem.\r\n>\r\n> Thanks.\r\n\r\nText\r\n"))
      .to eq("This gem is deprecated. Use new_gem.")
    expect(notice_in("This gem is no longer maintained.\n* a list\n")).to eq("This gem is no longer maintained.")
    expect(notice_in("# Old\n\n## Deprecation notice\nUse new_gem.\n")).to eq("Deprecation notice. Use new_gem.")
    expect(notice_in("🚨 Deprecation Notice 🚨\n\n**Use [new_gem](https://example.com)**\nsoon.\n\nMore\n")).to eq("Deprecation Notice. Use new_gem soon.")
    ["## Install\n", "- a list\n", "![badge](x)\n", "```\n", "---\n", ""].each do |rest|
      expect(notice_in("# Old\n\n## Deprecation notice\n\n#{rest}")).to eq("Deprecation notice")
    end
    long = "This gem is deprecated. #{'x' * 126}"
    expect(notice_in("# Old\n\n#{long}\n")).to eq(long)
    expect(notice_in("# Old\n\n#{long}yz\n")).to eq("#{long}...")
  end

  it "does not mistake other uses of these words for the end of the gem" do
    [
      "# Deprecation Toolkit\n\n## Deprecation policy\n",
      "# old\n\nThis version of rack is no longer supported.\n",
      "# old\n\nRuby 3.0 is end-of-life.\n\n### Deprecated in 0.9.0\n\n## End-of-life Rubies\n",
      "# old\n\nIt replaces `other`, which is no longer maintained.\n",
      "# old\n\nSupport for old_gem is deprecated in Rails.\n\nold_gem 1.x is no longer supported.\n",
      "# old\n\nThe old_gem-extras gem is deprecated.\n",
      "# old\n\nIn tests, this library is replaced by a fake.\n\nIf we no longer maintain this gem, fork it.\n",
      "# old\n\n## Changelog\n\n**Deprecated in favor of** `new_option`: `old_option`\n", "# old\n\n## Options\n\nDEPRECATED: old option --x\n",
      "# old\n\nVersion 1 of this gem is deprecated.\n\nThis gem is no longer supported on Ruby 1.9.\n",
      "# old\n\nThe master branch of this repository is deprecated.\n\nIf this gem is no longer maintained, tell us.\n",
      "# old\n\nThis gem has been renamed to match other gems.\n\n## Deprecated\n\n- an option\n",
      "# old\n\nold_gem is no longer actively maintained by the original author and\nhas been transferred to another organization.\n"
    ].each { |readme| expect(notice_in(readme)).to be_nil }
  end
end
