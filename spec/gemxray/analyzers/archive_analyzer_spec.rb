# frozen_string_literal: true

RSpec.describe GemXray::Analyzers::ArchiveAnalyzer do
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

  def stub_checker(archived:, error: nil)
    checker = instance_double(GemXray::ArchiveChecker)
    result = GemXray::ArchiveChecker::ArchiveResult.new(owner_repo: "owner/repo", archived: archived, error: error)
    allow(GemXray::ArchiveChecker).to receive(:new).and_return(checker)
    allow(checker).to receive(:check).and_return(result)
    checker
  end

  def build_analyzer(config:)
    parser = instance_double(GemXray::GemfileParser, from_rubygems_org?: true, local?: false)
    described_class.new(config: config, gemfile_parser: parser)
  end

  describe "#analyze" do
    # The code moved into the project, so the state of its former repository says nothing about it.
    it "looks up the repository of a gem in a local directory only when the configuration names it" do
      with_project("Gemfile" => %(gem "rspec", path: "engines/rspec"\n)) do |dir|
        parser = GemXray::GemfileParser.new(File.join(dir, "Gemfile"))
        requests = [{}, { rspec: "owner/repo" }].map do |overrides|
          http = FakeHttp.new
          config = build_config(dir, archive: { enabled: true, overrides: overrides })
          described_class.new(config: config, gemfile_parser: parser, http: http).analyze(parser.parse)
          http.requests.grep(/api\.github\.com/)
        end

        expect(requests).to eq([[], ["https://api.github.com/repos/owner/repo"]])
      end
    end

    it "starts with the oldest releases when there is no token, because GitHub soon refuses requests" do
      with_project("Gemfile" => "") do |dir|
        config = build_config(dir, archive: { enabled: true })
        finder = stub_finder("owner/repo")
        stub_checker(archived: true)
        { "new" => Time.utc(2026), "old" => Time.utc(2015), "fork" => nil }.each do |name, time|
          allow(finder).to receive(:last_release_at).with(name, published: true).and_return(time)
        end
        gems = %w[new old fork].map { |name| build_gem_entry(name: name) }

        allow(config).to receive(:archive_github_token).and_return(nil)
        expect(build_analyzer(config: config).analyze(gems).map(&:gem_name)).to eq(%w[fork old new])

        allow(config).to receive(:archive_github_token).and_return("token")
        expect(build_analyzer(config: config).analyze(gems).map(&:gem_name)).to eq(%w[new old fork])
      end
    end

    it "reports archived repositories" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir, archive: { enabled: true, github_token_env: "GITHUB_TOKEN" })
        stub_finder("owner/archived-repo")
        stub_checker(archived: true)
        analyzer = build_analyzer(config: config)

        gems = [build_gem_entry(name: "archived_gem")]
        results = analyzer.analyze(gems)

        expect(results.length).to eq(1)
        expect(results.first.reasons.first.type).to eq(:archived)
        expect(results.first.severity).to eq(:warning)
        expect(results.first.reasons.first.detail).to include("archived")
      end
    end

    it "does not report active repositories" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir, archive: { enabled: true, github_token_env: "GITHUB_TOKEN" })
        stub_finder("owner/active-repo")
        stub_checker(archived: false)
        analyzer = build_analyzer(config: config)

        gems = [build_gem_entry(name: "active_gem")]
        results = analyzer.analyze(gems)

        expect(results).to be_empty
      end
    end

    it "skips gems without GitHub repositories" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir, archive: { enabled: true, github_token_env: "GITHUB_TOKEN" })
        stub_finder(nil)
        analyzer = build_analyzer(config: config)

        gems = [build_gem_entry(name: "no_repo_gem")]
        results = analyzer.analyze(gems)

        expect(results).to be_empty
      end
    end

    it "skips whitelisted gems" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir, whitelist: ["skip_me"], archive: { enabled: true, github_token_env: "GITHUB_TOKEN" })
        stub_finder("owner/repo")
        stub_checker(archived: true)
        analyzer = build_analyzer(config: config)

        gems = [build_gem_entry(name: "skip_me")]
        results = analyzer.analyze(gems)

        expect(results).to be_empty
      end
    end

    it "skips gems with checker errors" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir, archive: { enabled: true, github_token_env: "GITHUB_TOKEN" })
        stub_finder("owner/repo")
        stub_checker(archived: nil, error: "rate limit exceeded")
        analyzer = build_analyzer(config: config)

        gems = [build_gem_entry(name: "error_gem")]
        results = analyzer.analyze(gems)

        expect(results).to be_empty
      end
    end
  end
end
