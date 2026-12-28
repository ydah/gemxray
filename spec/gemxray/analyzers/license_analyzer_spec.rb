# frozen_string_literal: true

RSpec.describe GemXray::Analyzers::LicenseAnalyzer do
  def build_gem_entry(name:, version: nil, groups: [])
    GemXray::GemEntry.new(
      name: name,
      version: version,
      groups: groups,
      line_number: 1
    )
  end

  def build_analyzer(config:, fetcher: nil, matcher: nil)
    parser = instance_double(GemXray::GemfileParser, resolved_version: nil, from_rubygems_org?: true, local?: false, github_revisions: {})
    described_class.new(config: config, gemfile_parser: parser)
  end

  def stub_fetcher(licenses:, source: :local)
    fetcher = instance_double(GemXray::LicenseFetcher)
    info = GemXray::LicenseFetcher::GemLicenseInfo.new(
      name: "gem", version: "1.0", licenses: licenses, source: source, homepage: nil
    )
    allow(GemXray::LicenseFetcher).to receive(:new).and_return(fetcher)
    allow(fetcher).to receive(:fetch).and_return(info)
    fetcher
  end

  describe "#analyze" do
    it "reports license violations when not in allowed list" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir, license: { enabled: true, allowed: ["MIT"], deny_unknown: false })
        stub_fetcher(licenses: ["GPL-3.0"])
        analyzer = build_analyzer(config: config)

        gems = [build_gem_entry(name: "gpl_gem")]
        results = analyzer.analyze(gems)

        expect(results.length).to eq(1)
        expect(results.first.reasons.first.type).to eq(:license_violation)
        expect(results.first.severity).to eq(:danger)
        expect(results.first.reasons.first.detail).to include("GPL-3.0")
      end
    end

    it "asks for the license of the locked version" do
      with_project("Gemfile" => "") do |dir|
        fetcher = stub_fetcher(licenses: ["MIT"])
        parser = instance_double(GemXray::GemfileParser, from_rubygems_org?: true, local?: false, github_revisions: {})
        allow(parser).to receive(:resolved_version) { |name| "2.1.0" if name == "locked" }
        gems = %w[locked declared].map { |name| build_gem_entry(name: name, version: "2.0") }
        described_class.new(config: build_config(dir, license: { enabled: true }), gemfile_parser: parser).analyze(gems)

        expect(fetcher).to have_received(:fetch).with("locked", hash_including(version: "2.1.0"))
        expect(fetcher).to have_received(:fetch).with("declared", hash_including(version: "2.0"))
      end
    end

    it "names the licenses that are allowed, too, and how to accept the others" do
      with_project("Gemfile" => "") do |dir|
        stub_fetcher(licenses: %w[Ruby GPL-2.0])
        analyzer = build_analyzer(config: build_config(dir, license: { enabled: true, allowed: %w[Ruby MIT] }))
        result = analyzer.analyze([build_gem_entry(name: "both")]).first

        expect(result.reasons.first.detail).to eq("license not in allowed list: GPL-2.0 (the gem also names Ruby, which is allowed)")
        expect(result.suggestion).to include("overrides.both.ignore: [license]")
      end
    end

    it "checks dependencies on request and names what brings them in" do
      lock = <<~LOCK
        PATH
          remote: .
          specs:
            own (1.0.0)

        GEM
          remote: https://rubygems.org/
          specs:
            parent (1.0.0)
              middle
            middle (1.0.0)
              child
            child (1.0.0)

        PLATFORMS
          ruby

        DEPENDENCIES
          parent
      LOCK
      stub_fetcher(licenses: ["GPL-3.0"])
      scan = lambda do |files, dependencies|
        with_project({ "Gemfile" => %(source "https://rubygems.org"\ngem "parent"\n) }.merge(files)) do |dir|
          config = build_config(dir, only: ["license"], license: { enabled: true, allowed: ["MIT"], dependencies: dependencies })
          GemXray::Scanner.new(config).run
        end
      end

      expect(scan.call({ "Gemfile.lock" => lock }, false).results.map(&:gem_name)).to eq(["parent"])
      results = scan.call({ "Gemfile.lock" => lock }, true).results
      expect(results.to_h { |result| [result.gem_name, result.reasons.map(&:detail).drop(1)] }).to eq(
        "parent" => [], "middle" => ["installed through parent -> middle"], "child" => ["installed through parent -> middle -> child"]
      )
      expect(results.map(&:reason_types)).to all(eq([:license_violation]))
      expect(scan.call({}, true).warnings).to include(/no lockfile, so only the licenses/)
    end

    it "leaves out gems from a local path but not from git" do
      lock = <<~LOCK
        GIT
          remote: https://github.com/example/forked.git
          revision: abc
          specs:
            forked (1.0.0)

        PATH
          remote: modules/budgets
          specs:
            budgets (1.0.0)

        PLATFORMS
          ruby

        DEPENDENCIES
          budgets!
          forked!
      LOCK
      gemfile = %(gem "budgets", path: "modules/budgets"\ngem "forked", git: "https://github.com/example/forked.git"\n)
      [{ "Gemfile" => gemfile, "Gemfile.lock" => lock }, { "Gemfile" => gemfile }].each do |files|
        with_project(files) do |dir|
          parser = GemXray::GemfileParser.new(File.join(dir, "Gemfile"))
          analyzer = described_class.new(config: build_config(dir, license: { enabled: true }), gemfile_parser: parser)

          expect(analyzer.analyze(parser.parse).map(&:gem_name)).to eq(["forked"])
        end
      end
    end

    it "does not report gems with allowed licenses" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir, license: { enabled: true, allowed: ["MIT"], deny_unknown: false })
        stub_fetcher(licenses: ["MIT"])
        analyzer = build_analyzer(config: config)

        gems = [build_gem_entry(name: "mit_gem")]
        results = analyzer.analyze(gems)

        expect(results).to be_empty
      end
    end

    it "reports unknown licenses as warning by default" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir, license: { enabled: true, allowed: ["MIT"], deny_unknown: false })
        stub_fetcher(licenses: [])
        analyzer = build_analyzer(config: config)

        gems = [build_gem_entry(name: "no_license_gem")]
        results = analyzer.analyze(gems)

        expect(results.length).to eq(1)
        expect(results.first.reasons.first.type).to eq(:license_unknown)
        expect(results.first.severity).to eq(:warning)
      end
    end

    it "does not say that a gem has no license if nobody could read the gem" do
      with_project("Gemfile" => "") do |dir|
        reported = lambda do |source|
          stub_fetcher(licenses: [], source: source)
          result = build_analyzer(config: build_config(dir)).analyze([build_gem_entry(name: "gem")]).first
          [result.reasons.first.detail, result.suggestion]
        end

        expect(reported.call(:local)).to match(["no license information found", start_with("Look for the license")])
        expect(reported.call(:unknown)).to match([/not installed and could not be read online/, start_with("Run bundle install and check again, or look for the license")])
      end
    end

    it "reports unknown licenses as danger when deny_unknown is true" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir, license: { enabled: true, allowed: ["MIT"], deny_unknown: true })
        stub_fetcher(licenses: [])
        analyzer = build_analyzer(config: config)

        gems = [build_gem_entry(name: "no_license_gem")]
        results = analyzer.analyze(gems)

        expect(results.first.severity).to eq(:danger)
      end
    end

    it "skips analysis when no allowed list is configured and license is present" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir, license: { enabled: true, allowed: [], deny_unknown: false })
        stub_fetcher(licenses: ["GPL-3.0"])
        analyzer = build_analyzer(config: config)

        gems = [build_gem_entry(name: "any_gem")]
        results = analyzer.analyze(gems)

        expect(results).to be_empty
      end
    end

    it "skips whitelisted gems" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir, whitelist: ["skip_me"], license: { enabled: true, allowed: ["MIT"], deny_unknown: false })
        stub_fetcher(licenses: ["GPL-3.0"])
        analyzer = build_analyzer(config: config)

        gems = [build_gem_entry(name: "skip_me")]
        results = analyzer.analyze(gems)

        expect(results).to be_empty
      end
    end
  end
end
