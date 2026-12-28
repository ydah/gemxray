# frozen_string_literal: true

RSpec.describe GemXray::Analyzers::DeprecatedAnalyzer do
  def build_gem_entry(name:, version: nil, groups: [])
    GemXray::GemEntry.new(
      name: name,
      version: version,
      groups: groups,
      line_number: 3
    )
  end

  def deprecation_info(name:, version: "1.0.0", yanked: false, post_install_message: nil,
                       readme_notice: nil, readme_url: nil, successor: nil)
    GemXray::DeprecatedGemFetcher::GemDeprecationInfo.new(
      name: name,
      version: version,
      yanked: yanked,
      post_install_message: post_install_message,
      readme_notice: readme_notice,
      readme_url: readme_url,
      successor: successor,
      source: :rubygems_version
    )
  end

  def stub_fetcher(info)
    fetcher = instance_double(GemXray::DeprecatedGemFetcher)
    allow(GemXray::DeprecatedGemFetcher).to receive(:new).and_return(fetcher)
    allow(fetcher).to receive(:fetch).and_return(info)
    fetcher
  end

  def build_analyzer(config:)
    parser = instance_double(GemXray::GemfileParser, from_rubygems_org?: true, dependency_entries: [])
    allow(parser).to receive(:resolved_version).and_return(Gem::Version.new("1.0.0"))
    described_class.new(config: config, gemfile_parser: parser)
  end

  describe "#analyze" do
    it "reports yanked gems as danger" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir, deprecated: { enabled: true, check_readme: true })
        stub_fetcher(deprecation_info(name: "old_gem", yanked: true))
        analyzer = build_analyzer(config: config)

        results = analyzer.analyze([build_gem_entry(name: "old_gem")])

        expect(results.length).to eq(1)
        expect(results.first.severity).to eq(:danger)
        expect(results.first.reasons.first.type).to eq(:deprecated_yanked)
        expect(results.first.reasons.first.detail).to include("has been yanked")
        expect(results.first.suggestion).to eq("Update old_gem to a version that is still available")
      end
    end

    it "reports yanked versions of gems that others need, but does not ask about gems from other sources" do
      lock = <<~LOCK
        GEM
          remote: https://gems.example.com/
          specs:
            in_house (1.0)

        GEM
          remote: https://rubygems.org/
          specs:
            direct (1.0)
              gone (>= 1)
              in_house
              kept
            gone (1.1)
            kept (1.0)
            skipped (1.1)
      LOCK
      with_project("Gemfile" => %(gem "direct"\n), "Gemfile.lock" => lock) do |dir|
        http = FakeHttp.new(%w[direct gone kept skipped in_house].to_h { |name| ["https://index.rubygems.org/info/#{name}", "---\n1.0 |checksum:a\n"] })
        parser = GemXray::GemfileParser.new(File.join(dir, "Gemfile"))
        config = build_config(dir, whitelist: ["skipped"], deprecated: { check_readme: false })
        analyzer = described_class.new(config: config, gemfile_parser: parser, http: http, dependency_resolver: GemXray::DependencyResolver.new(parser.dependency_tree))

        results = analyzer.analyze(parser.parse)

        expect(results.map(&:gem_name)).to eq(["gone"])
        expect(results.first).to have_attributes(severity: :danger, suggestion: end_with("still available: bundle update --conservative gone"))
        expect(results.first.reasons.map(&:detail)).to eq(["gone 1.1 has been yanked from RubyGems", "installed through direct -> gone"])
        expect(http.requests.grep(/in_house/)).to be_empty
      end
    end

    it "asks about the locked version, or about an exact one in the Gemfile" do
      with_project("Gemfile" => "") do |dir|
        fetcher = stub_fetcher(deprecation_info(name: "active"))
        parser = instance_double(GemXray::GemfileParser, from_rubygems_org?: true, local?: false, github_revisions: {}, dependency_entries: [])
        allow(parser).to receive(:resolved_version) { |name| "2.1.0" if name == "locked" }
        gems = { "locked" => "~> 2.0", "exact" => "1.4", "open" => "~> 3.0" }.map { |name, version| build_gem_entry(name: name, version: version) }
        described_class.new(config: build_config(dir, deprecated: { enabled: true }), gemfile_parser: parser).analyze(gems)

        { "locked" => "2.1.0", "exact" => Gem::Version.new("1.4"), "open" => nil }.each do |name, version|
          expect(fetcher).to have_received(:fetch).with(name, hash_including(version: version))
        end
      end
    end

    it "reports deprecated post_install_message as warning" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir, deprecated: { enabled: true, check_readme: true })
        stub_fetcher(
          deprecation_info(
            name: "old_gem",
            post_install_message: "This gem is deprecated. Use new_gem instead."
          )
        )
        analyzer = build_analyzer(config: config)

        results = analyzer.analyze([build_gem_entry(name: "old_gem")])

        expect(results.length).to eq(1)
        expect(results.first.severity).to eq(:warning)
        expect(results.first.reasons.first.type).to eq(:deprecated_post_install_message)
      end
    end

    it "reports README deprecation as warning" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir, deprecated: { enabled: true, check_readme: true })
        stub_fetcher(
          deprecation_info(
            name: "readme_gem",
            readme_notice: "Use new_gem",
            readme_url: "https://raw.githubusercontent.com/example/readme_gem/HEAD/README.md"
          )
        )
        analyzer = build_analyzer(config: config)

        results = analyzer.analyze([build_gem_entry(name: "readme_gem")])

        expect(results.length).to eq(1)
        expect(results.first.severity).to eq(:warning)
        expect(results.first.reasons.first.type).to eq(:deprecated_readme)
        expect(results.first.reasons.first.detail).to include(%(README says "Use new_gem"))
        expect(results.first.suggestion).to include("maintained alternative")
      end
    end

    it "names the gem that replaced another one" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir, deprecated: { enabled: true, check_readme: true })
        find = lambda do |**info|
          stub_fetcher(deprecation_info(name: "old_gem", successor: "new_gem", **info))
          build_analyzer(config: config).analyze([build_gem_entry(name: "old_gem")]).first
        end

        expect(find.call.reasons.map(&:detail)).to eq(["old_gem ended and was replaced by new_gem"])
        expect(find.call).to have_attributes(severity: :warning, suggestion: "Replace old_gem with new_gem")
        expect(find.call(readme_notice: "This gem is deprecated").reasons.map(&:type)).to eq([:deprecated_readme])
        expect(find.call(readme_notice: "This gem is deprecated").suggestion).to eq("Replace old_gem with new_gem")
      end
    end

    it "does not report active gems" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir, deprecated: { enabled: true, check_readme: true })
        stub_fetcher(deprecation_info(name: "active_gem"))
        analyzer = build_analyzer(config: config)

        results = analyzer.analyze([build_gem_entry(name: "active_gem")])

        expect(results).to be_empty
      end
    end

    it "skips whitelisted gems" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(
          dir,
          whitelist: ["skip_me"],
          deprecated: { enabled: true, check_readme: true }
        )
        stub_fetcher(deprecation_info(name: "skip_me", yanked: true))
        analyzer = build_analyzer(config: config)

        results = analyzer.analyze([build_gem_entry(name: "skip_me")])

        expect(results).to be_empty
      end
    end
  end
end
