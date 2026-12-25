# frozen_string_literal: true

require "zlib"

RSpec.describe GemXray::PublishedGems do
  def routes(**specs)
    index = { "https://index.rubygems.org/info/some_gem" => "---\n#{specs.keys.map { |version| "#{version} |checksum:abc\n" }.join}3.0-java |checksum:abc\n" }
    specs.compact.to_h { |version, spec| ["https://index.rubygems.org/quick/Marshal.4.8/some_gem-#{version}.gemspec.rz", spec] }.merge(index)
  end

  def packed(version, &)
    Zlib::Deflate.deflate(Marshal.dump(Gem::Specification.new("some_gem", version, &)))
  end

  it "lists the versions for all platforms" do
    gems = described_class.new(FakeHttp.new(routes("1.0": nil, "2.0.beta1": nil)))

    expect(gems.versions("some_gem").map(&:to_s)).to eq(%w[1.0 2.0.beta1])
    expect(gems.versions("other_gem")).to eq([])
  end

  context "when RubyGems can read published gemspecs safely" do
    before { skip "needs RubyGems 3.5" unless defined?(Gem::SafeMarshal) }

    it "reads the gemspec of the latest release" do
      http = FakeHttp.new(routes("1.0": packed("1.0"), "1.10": packed("1.10") { |gem| gem.metadata = nil }, "2.0.beta1": packed("2.0.beta1")))

      expect(described_class.new(http).latest_spec("some_gem")).to have_attributes(version: Gem::Version.new("1.10"), metadata: {})
    end

    it "returns nil for what it cannot read" do
      gems = described_class.new(FakeHttp.new(routes("1.0": "broken", "1.1": Zlib::Deflate.deflate(Marshal.dump(Object.new)))))

      expect(["1.0", "1.1", "1.2", ">= 1", nil].map { |version| gems.spec("some_gem", version) }).to all(be_nil)
      expect(gems.latest_spec("other_gem")).to be_nil
    end

    it "tells the repository without asking the API" do
      http = FakeHttp.new(routes("1.0": packed("1.0") { |gem| gem.homepage = "https://github.com/example/some_gem" }))

      expect(GemXray::RepositoryFinder.new(http: http).find("some_gem")).to eq("example/some_gem")
      expect(http.requests.grep(%r{/api/})).to be_empty
    end
  end
end
