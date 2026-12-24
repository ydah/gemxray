# frozen_string_literal: true

RSpec.describe GemXray::Analyzers::UnmaintainedAnalyzer do
  def build_gem_entry(name:, version: nil, groups: [])
    GemXray::GemEntry.new(
      name: name,
      version: version,
      groups: groups,
      line_number: 1
    )
  end

  def stub_finder(owner_repo)
    finder = instance_double(GemXray::RepositoryFinder)
    allow(GemXray::RepositoryFinder).to receive(:new).and_return(finder)
    allow(finder).to receive_messages(find: owner_repo, last_release_at: nil)
    finder
  end

  def stub_checker(pushed_at:, latest_release_at: nil, error: nil)
    checker = instance_double(GemXray::UnmaintainedChecker)
    result = GemXray::UnmaintainedChecker::ActivityResult.new(
      owner_repo: "owner/repo",
      pushed_at: pushed_at,
      latest_release_at: latest_release_at,
      error: error
    )
    allow(GemXray::UnmaintainedChecker).to receive(:new).and_return(checker)
    allow(checker).to receive(:check).and_return(result)
    checker
  end

  def build_analyzer(config:)
    parser = instance_double(GemXray::GemfileParser, from_rubygems_org?: true, local?: false)
    described_class.new(config: config, gemfile_parser: parser)
  end

  around do |example|
    original_tz = ENV["TZ"]
    ENV["TZ"] = "UTC"
    example.run
  ensure
    ENV["TZ"] = original_tz
  end

  describe "#analyze" do
    # The code moved into the project, so the state of its former repository says nothing about it.
    it "looks up the repository of a gem in a local directory only when the configuration names it" do
      with_project("Gemfile" => %(gem "rspec", path: "engines/rspec"\n)) do |dir|
        parser = GemXray::GemfileParser.new(File.join(dir, "Gemfile"))
        requests = [{}, { rspec: "owner/repo" }].map do |overrides|
          http = FakeHttp.new
          config = build_config(dir, unmaintained: { enabled: true, overrides: overrides })
          described_class.new(config: config, gemfile_parser: parser, http: http).analyze(parser.parse)
          http.requests.grep(/api\.github\.com/)
        end

        expect(requests).to eq([[], ["https://api.github.com/repos/owner/repo"]])
      end
    end

    it "reports repositories without recent commits or releases" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir, unmaintained: { enabled: true, threshold_days: 730, github_token_env: "GITHUB_TOKEN" })
        stub_finder("owner/stale-repo")
        stub_checker(pushed_at: "2020-01-01T00:00:00Z", latest_release_at: "2021-01-01T00:00:00Z")
        analyzer = build_analyzer(config: config)

        results = analyzer.analyze([build_gem_entry(name: "stale_gem")])

        expect(results.length).to eq(1)
        expect(results.first.reasons.first.type).to eq(:unmaintained)
        expect(results.first.severity).to eq(:warning)
        expect(results.first.reasons.first.detail).to include("last activity was 2021-01-01")
      end
    end

    it "judges gems without a repository by their last release" do
      with_project("Gemfile" => "") do |dir|
        config = build_config(dir, unmaintained: { enabled: true })
        details = lambda do |owner_repo, released_at, error: nil|
          finder = stub_finder(owner_repo)
          allow(finder).to receive(:last_release_at).and_return(released_at)
          stub_checker(pushed_at: nil, error: error)
          build_analyzer(config: config).analyze([build_gem_entry(name: "some_gem")]).map { |result| result.reasons.first.detail }
        end

        expect(details.call(nil, Time.utc(2009, 7, 25)))
          .to eq(["the last release was on 2009-07-25, and it names no GitHub repository (threshold: 2.0 years)"])
        expect(details.call("me/gone", Time.utc(2009, 7, 25), error: "repository not found").first).to include("me/gone no longer exists")
        expect(details.call(nil, Time.now)).to eq([])
        expect(details.call(nil, nil)).to eq([])
        expect(details.call("me/busy", Time.utc(2009), error: "rate limited")).to eq([])
      end
    end

    it "spares requests to GitHub for gems with a recent release when there is no token" do
      with_project("Gemfile" => "") do |dir|
        config = build_config(dir, unmaintained: { enabled: true })
        finder = stub_finder("owner/repo")
        checker = stub_checker(pushed_at: "2020-01-01T00:00:00Z")
        allow(finder).to receive(:last_release_at).with("fresh", published: true).and_return(Time.now - 86_400)
        allow(finder).to receive(:last_release_at).with("stale", published: true).and_return(Time.utc(2020))
        gems = %w[fresh stale].map { |name| build_gem_entry(name: name) }

        allow(config).to receive(:unmaintained_github_token).and_return(nil)
        expect(build_analyzer(config: config).analyze(gems).map(&:gem_name)).to eq(["stale"])
        expect(checker).to have_received(:check).once.with("owner/repo", threshold: anything, released_at: Time.utc(2020))

        allow(config).to receive(:unmaintained_github_token).and_return("token")
        expect(build_analyzer(config: config).analyze(gems).map(&:gem_name)).to eq(%w[fresh stale])
      end
    end

    it "does not report repositories with recent releases" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir, unmaintained: { enabled: true, threshold_days: 730, github_token_env: "GITHUB_TOKEN" })
        stub_finder("owner/active-repo")
        stub_checker(pushed_at: "2020-01-01T00:00:00Z", latest_release_at: Time.now.iso8601)
        analyzer = build_analyzer(config: config)

        results = analyzer.analyze([build_gem_entry(name: "active_gem")])

        expect(results).to be_empty
      end
    end

    it "skips gems without GitHub repositories" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir, unmaintained: { enabled: true, threshold_days: 730, github_token_env: "GITHUB_TOKEN" })
        stub_finder(nil)
        analyzer = build_analyzer(config: config)

        results = analyzer.analyze([build_gem_entry(name: "no_repo_gem")])

        expect(results).to be_empty
      end
    end

    it "skips checker errors" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir, unmaintained: { enabled: true, threshold_days: 730, github_token_env: "GITHUB_TOKEN" })
        stub_finder("owner/repo")
        stub_checker(pushed_at: nil, error: "rate limit exceeded")
        analyzer = build_analyzer(config: config)

        results = analyzer.analyze([build_gem_entry(name: "error_gem")])

        expect(results).to be_empty
      end
    end

    it "skips whitelisted gems" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(
          dir,
          whitelist: ["skip_me"],
          unmaintained: { enabled: true, threshold_days: 730, github_token_env: "GITHUB_TOKEN" }
        )
        stub_finder("owner/repo")
        stub_checker(pushed_at: "2020-01-01T00:00:00Z")
        analyzer = build_analyzer(config: config)

        results = analyzer.analyze([build_gem_entry(name: "skip_me")])

        expect(results).to be_empty
      end
    end
  end
end
