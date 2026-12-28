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

  it "reads the published gemspec instead of asking the API, if RubyGems can read it safely" do
    skip "needs RubyGems 3.5" unless defined?(Gem::SafeMarshal)

    spec = Gem::Specification.new("some_gem", "1.0") { |gem| gem.licenses = ["MIT"] }
    with_page = Gem::Specification.new("some_gem", "1.0") { |gem| gem.homepage = "https://example.com" }
    published = "https://index.rubygems.org/quick/Marshal.4.8/some_gem-1.0.gemspec.rz"
    api = { "https://rubygems.org/api/v2/rubygems/some_gem/versions/1.0.json" => { "version" => "1.0", "licenses" => ["Ruby"] } }
    fetch = ->(body) { described_class.new(http: FakeHttp.new(api.merge(published => body))).fetch("some_gem", version: "1.0") }

    expect(fetch.call(Zlib::Deflate.deflate(Marshal.dump(spec))))
      .to have_attributes(licenses: ["MIT"], version: "1.0", source: :rubygems, homepage: "https://rubygems.org/gems/some_gem")
    expect(fetch.call(Zlib::Deflate.deflate(Marshal.dump(with_page))).homepage).to eq("https://example.com")
    expect(fetch.call("broken").licenses).to eq(["Ruby"])
    expect(fetch.call(Zlib::Deflate.deflate(Marshal.dump(Object.new))).licenses).to eq(["Ruby"])
  end

  it "names the page of the gem, or else the one on RubyGems.org" do
    page = lambda do |**data|
      described_class.new(http: FakeHttp.new(api_url => { "version" => "2.0", "licenses" => ["MIT"] }.merge(data.transform_keys(&:to_s)))).fetch("some_gem").homepage
    end

    expect(page.call(homepage_uri: "https://example.com", project_uri: "https://rubygems.org/gems/some_gem")).to eq("https://example.com")
    expect(page.call(project_uri: "https://rubygems.org/gems/some_gem")).to eq("https://rubygems.org/gems/some_gem")
  end

  it "asks for the license of the exact version" do
    http = FakeHttp.new(
      "https://rubygems.org/api/v2/rubygems/some_gem/versions/1.0.json" => { "version" => "1.0", "licenses" => ["GPL-3.0"] },
      api_url => { "version" => "2.0", "licenses" => ["MIT"] }
    )

    result = described_class.new(http: http).fetch("some_gem", version: "1.0")

    expect(result).to have_attributes(licenses: ["GPL-3.0"], version: "1.0")
  end

  it "reads the license file when nothing is declared" do
    license_file = instance_double(GemXray::LicenseFile, licenses_of: ["MIT"])
    http = FakeHttp.new(api_url => { "version" => "2.0", "licenses" => nil })
    fetch = ->(**options) { described_class.new(http: http, license_file: license_file).fetch("some_gem", version: "2.0", **options) }

    expect(fetch.call).to have_attributes(licenses: ["MIT"], source: :license_file, version: "2.0")
    expect(fetch.call(published: false)).to have_attributes(licenses: [], source: :unknown)
    expect(license_file).to have_received(:licenses_of).once.with("some_gem", "2.0")
  end

  it "does not look up gems from other sources on RubyGems.org" do
    http = FakeHttp.new(api_url => { "version" => "2.0", "licenses" => ["MIT"] })

    result = described_class.new(http: http).fetch("some_gem", version: "2.0", published: false)

    expect(result).to have_attributes(licenses: [], source: :unknown)
    expect(http.requests).to be_empty
  end

  it "reads the gemspec of a gem that comes from GitHub" do
    url = "https://raw.githubusercontent.com/example/some_gem/abc/some_gem.gemspec"
    licenses = lambda do |line|
      http = FakeHttp.new(url => "Gem::Specification.new do |s|\n  # s.license = 'WTFPL'\n  #{line}\nend\n")
      source = instance_double(GemXray::GithubSource, package: nil)
      described_class.new(http: http, github_source: source).fetch("some_gem", version: "2.0", published: false, github: %w[example/some_gem abc]).licenses
    end

    expect(licenses.call(%(s.license     = "MIT"))).to eq(["MIT"])
    expect(licenses.call(%(spec.licenses = ['MIT', "Ruby"]))).to eq(%w[MIT Ruby])
    expect(licenses.call(%q(s.licenses = %w(LGPL-2.1+ MIT)))).to eq(%w[LGPL-2.1+ MIT])
    expect(licenses.call(%(s.name = "some_gem"))).to eq([])
  end

  it "searches the repository when the gemspec has another name or no license" do
    Dir.mktmpdir do |dir|
      gemspec = File.join(dir, "other_name.gemspec")
      package = GemXray::GithubSource::Package.new(full_gem_path: dir, gemspec_path: gemspec)
      source = instance_double(GemXray::GithubSource)
      allow(source).to receive(:package).with("some_gem", "example/some_gem", "abc").and_return(package)
      fetch = -> { described_class.new(http: FakeHttp.new, github_source: source).fetch("some_gem", published: false, github: %w[example/some_gem abc]) }

      File.write(gemspec, "s.license = 'Ruby'\n")
      expect(fetch.call).to have_attributes(licenses: ["Ruby"], source: :github)
      File.write(gemspec, "")
      expect(fetch.call.licenses).to eq([])
      FileUtils.cp(File.join(GemXray.root, "data", "licenses", "MIT.txt"), File.join(dir, "LICENSE"))
      expect(fetch.call).to have_attributes(licenses: ["MIT"], source: :license_file)
      allow(source).to receive(:package).and_raise(SocketError)
      expect(fetch.call).to have_attributes(licenses: [], source: :unknown)
    end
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
