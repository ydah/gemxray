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

    expect(result).to have_attributes(readme_deprecated: true, readme_url: readme_url)
    expect(result).to be_deprecated
  end
end
