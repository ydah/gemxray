# frozen_string_literal: true

RSpec.describe GemXray::Scanner do
  before do
    security_fetcher = instance_double(GemXray::SecurityAdvisoryFetcher, fetch: [])
    allow(GemXray::SecurityAdvisoryFetcher).to receive(:new).and_return(security_fetcher)
    deprecated_info = GemXray::DeprecatedGemFetcher::GemDeprecationInfo.new(
      name: "gem",
      version: "1.0.0",
      yanked: false,
      post_install_message: nil,
      readme_notice: nil,
      readme_url: nil,
      source: :unknown
    )
    deprecated_fetcher = instance_double(GemXray::DeprecatedGemFetcher, fetch: deprecated_info, yanked?: false)
    allow(GemXray::DeprecatedGemFetcher).to receive(:new).and_return(deprecated_fetcher)
    unmaintained_analyzer = instance_double(GemXray::Analyzers::UnmaintainedAnalyzer, analyze: [], warnings: [])
    allow(GemXray::Analyzers::UnmaintainedAnalyzer).to receive(:new).and_return(unmaintained_analyzer)
  end

  describe "#run" do
    it "returns a Report with detected issues" do
      with_project(sample_project_files) do |dir|
        config = build_config(dir)
        report = described_class.new(config).run

        expect(report).to be_a(GemXray::Report)
        expect(report.results).to be_an(Array)
        expect(report.ruby_version).to be_a(String)
        expect(report.version).to eq(GemXray::VERSION)
        expect(report.scanned_at).to be_a(String)
      end
    end

    it "updates Rails before other gems, because Bundler can leave it at the old version together with them" do
      command = lambda do |*names|
        results = names.map { |name| GemXray::Result.new(gem_name: name, suggestion: "Update #{name}: bundle update --conservative #{name}", severity: :danger) }
        GemXray::Report.new(version: "1", ruby_version: "4.0", rails_version: nil, scanned_at: "now", results: results).update_command
      end

      expect(command.call("sidekiq", "rails", "puma")).to eq("bundle update --conservative rails && bundle update --conservative puma sidekiq")
      expect(command.call("actionpack", "activerecord")).to eq("bundle update --conservative actionpack activerecord")
      expect(command.call("puma", "sidekiq")).to eq("bundle update --conservative puma sidekiq")
      expect(command.call("rails")).to be_nil
    end

    it "suggests commands that find the Gemfile from the current directory" do
      hints = { "rack" => "Update rack: bundle update --conservative rack", "rexml" => "until then, bundle update --conservative rexml reduces it",
                "nokogiri" => "Run `bundle lock --add-platform ruby`", "bundler" => "Update Bundler: bundle update --bundler", "own" => "Run bundle install and check again" }
      results = -> { hints.map { |name, hint| GemXray::Result.new(gem_name: name, suggestion: hint, severity: :danger) } }
      analyzer = instance_double(GemXray::Analyzers::LicenseAnalyzer, warnings: [])
      allow(analyzer).to receive(:analyze) { results.call }
      allow(GemXray::Analyzers::LicenseAnalyzer).to receive(:new).and_return(analyzer)
      run = lambda do |gemfile, within|
        with_project(gemfile => "") do |project_dir|
          dir = File.realpath(project_dir)
          Dir.chdir(File.join(dir, within)) { described_class.new(GemXray::Config.load(gemfile_path: File.expand_path(gemfile, dir), only: %w[license])).run }
        end
      end

      report = run.call("my api/Gemfile", "my api")
      expect(report.results.map(&:suggestion)).to match_array(hints.values)
      expect(report.update_command).to eq("bundle update --conservative rack rexml")

      report = run.call("my api/Gemfile", ".")
      expect(report.results.map(&:suggestion)).to contain_exactly(
        'Update rack: bundle update --gemfile "my api/Gemfile" --conservative rack',
        'until then, bundle update --gemfile "my api/Gemfile" --conservative rexml reduces it',
        'Run `bundle lock --gemfile "my api/Gemfile" --add-platform ruby`',
        'Update Bundler: bundle update --gemfile "my api/Gemfile" --bundler',
        'Run bundle install --gemfile "my api/Gemfile" and check again'
      )
      expect(report.update_command).to eq('bundle update --gemfile "my api/Gemfile" --conservative rack rexml')
      expect(run.call("api/Gemfile", ".").update_command).to eq("bundle update --gemfile api/Gemfile --conservative rack rexml")
      expect(run.call("日本語/Gemfile", ".").update_command).to eq("bundle update --gemfile 日本語/Gemfile --conservative rack rexml")
      expect(run.call("a$b (v2)/Gemfile", ".").update_command).to eq('bundle update --gemfile "a\\$b (v2)/Gemfile" --conservative rack rexml')
    end

    it "lets the analyzers wait for the network at the same time" do
      arrivals = Queue.new
      analyzers = [GemXray::Analyzers::LicenseAnalyzer, GemXray::Analyzers::ArchiveAnalyzer].map do |analyzer_class|
        analyzer = instance_double(analyzer_class, warnings: [])
        allow(analyzer_class).to receive(:new).and_return(analyzer)
        analyzer
      end
      met = analyzers.map do |analyzer|
        Queue.new.tap do |result|
          allow(analyzer).to receive(:analyze) do
            arrivals << true
            deadline = Time.now + 2
            sleep(0.01) until arrivals.size == 2 || Time.now > deadline
            result << (arrivals.size == 2)
            []
          end
        end
      end

      with_project(sample_project_files) do |dir|
        described_class.new(build_config(dir, only: %w[license archive])).run
      end
      expect(met.map(&:pop)).to eq([true, true])
    end

    it "detects redundant gems in sample project" do
      with_project(sample_project_files) do |dir|
        config = build_config(dir, only: ["redundant"])
        report = described_class.new(config).run

        gem_names = report.results.map(&:gem_name)
        expect(gem_names).to include("net-imap")
      end
    end

    it "says which analyzers need a lockfile" do
      with_project("Gemfile" => %(gem "rack"\n)) do |dir|
        warnings = ->(*only) { described_class.new(build_config(dir, only: only)).run.warnings }

        expect(warnings.call("redundant", "missing", "version")).to eq(["there is no lockfile, so redundant and missing could not check anything"])
        expect(warnings.call("version")).to be_empty
        File.write("#{dir}/Gemfile.lock", "GEM\n  specs:\n    rack (3.0.0)\n\nDEPENDENCIES\n  rack\n")
        expect(warnings.call("missing")).to be_empty
        File.write("#{dir}/Gemfile", "")
        File.write("#{dir}/Gemfile.lock", "GEM\n  specs:\n\nDEPENDENCIES\n")
        expect(warnings.call("missing", "redundant", "security")).to be_empty
        File.write("#{dir}/Gemfile", %(gem "rack"\n))
        expect(warnings.call("missing", "security")).to contain_exactly(
          "the lockfile has no gems, so missing could not check anything",
          "the lockfile has no gems, so only gems with an exact version in the Gemfile were checked for vulnerabilities"
        )
      end
    end

    it "passes on what the settings, the Gemfile, and failed requests cast doubt on" do
      with_project("Gemfile" => %(gem "sidekiq"\nraise "x"\n), "Gemfile.lock" => "GEM\n  specs:\n    sidekiq (7.0.0)\n\nDEPENDENCIES\n  sidekiq\n") do |dir|
        failed = "results may be incomplete"
        allow_any_instance_of(GemXray::HttpClient).to receive(:failure_messages).and_return([failed])
        scanner = -> { described_class.new(build_config(dir, only: ["unused"], whitelist: ["sidekik"])) }

        expect(scanner.call.run.warnings).to include(/not installed: sidekik /, /Gemfile/, failed)
        expect(scanner.call.explain("sidekiq").warnings).to include(/Gemfile/, failed)
      end
    end

    it "respects the only filter" do
      with_project(sample_project_files) do |dir|
        config = build_config(dir, only: ["unused"])
        report = described_class.new(config).run

        types = report.results.flat_map(&:reason_types).uniq
        expect(types).to all(eq(:unused))
      end
    end

    it "applies severity threshold filtering" do
      with_project(sample_project_files) do |dir|
        config = build_config(dir, severity: "danger")
        report = described_class.new(config).run

        severities = report.results.map(&:severity).uniq
        expect(severities).to all(eq(:danger))
      end
    end

    it "applies severity overrides from config" do
      with_project(sample_project_files) do |dir|
        config = build_config(dir, overrides: { "net-imap": { severity: "danger" } })
        report = described_class.new(config).run

        net_imap = report.results.find { |r| r.gem_name == "net-imap" }
        expect(net_imap.severity).to eq(:danger) if net_imap
      end
    end

    it "merges results for the same gem from multiple analyzers" do
      with_project(sample_project_files) do |dir|
        config = build_config(dir)
        report = described_class.new(config).run

        gem_names = report.results.map(&:gem_name)
        expect(gem_names).to eq(gem_names.uniq)
      end
    end

    it "sorts the results" do
      with_project(sample_project_files) do |dir|
        keys = described_class.new(build_config(dir)).run.results.map(&:sort_key)

        expect(keys.length).to be > 1
        expect(keys).to eq(keys.sort)
      end
    end

    it "keeps the Gemfile order while looking gems up concurrently" do
      gemfile = Array.new(20) { |index| %(gem "gem#{index}"\n) }.join
      with_project("Gemfile" => gemfile) do |dir|
        analyzer = GemXray::Analyzers::LicenseAnalyzer.new(
          config: build_config(dir),
          gemfile_parser: GemXray::GemfileParser.new(File.join(dir, "Gemfile")),
          http: FakeHttp.new
        )
        gems = Array.new(20) { |index| GemXray::GemEntry.new(name: "gem#{index}") }

        expect(analyzer.analyze(gems).map(&:gem_name)).to eq(gems.map(&:name))
      end
    end

    it "leaves out findings that a comment in the Gemfile ignores" do
      gemfile = <<~RUBY
        gem "alpha" # gemxray:ignore unused -- systemd, "really"
        gem "beta", # gemxray:ignore redundant, unused
            require: false
        gem "gamma" # gemxray:ignore redundant
        # gemxray:ignore unused
        gem "delta"
        gem "epsilon", github: "me/epsilon#gemxray"
      RUBY
      scan = lambda do |content, **options|
        with_project("Gemfile" => content, "app.rb" => "puts 1\n") do |dir|
          described_class.new(build_config(dir, only: ["unused"], **options)).run.results.to_h { |result| [result.gem_name, result.severity] }
        end
      end

      expect(scan.call(gemfile).keys).to contain_exactly("gamma", "delta", "epsilon")
      expect(scan.call(gemfile, overrides: { gamma: { ignore: ["unused"] }, alpha: { ignore: ["license"] } }).keys).to contain_exactly("delta", "epsilon")
      # The other settings for the gem stay in effect.
      expect(scan.call(gemfile, overrides: { gamma: { severity: "info" } })).to include("gamma" => :info)
      expect { scan.call(%(gem "alpha" # gemxray:ignore\n)) }.to raise_error(GemXray::Error, /Gemfile:1: gemxray:ignore needs the names of analyzers/)
      expect { scan.call(%(gem "alpha" # gemxray:ignore unsed\n)) }.to raise_error(GemXray::Error, /unknown analyzer: unsed/)
    end

    it "warns about comments in the Gemfile that have no effect" do
      gemfile = <<~RUBY
        # gemxray:ignore unused
        gem "alpha"
        # gem "beta" # gemxray:ignore unused
        %w[gamma delta].each do |name|
          gem name # gemxray: ignore unused
        end
        gem "epsilon" # gemxray: ignore unused
        eval_gemfile "extra.rb"
      RUBY
      with_project("Gemfile" => gemfile, "extra.rb" => %(gem "zeta" # gemxray:ignore unused\n), "app.rb" => "puts 1\n") do |dir|
        report = described_class.new(build_config(dir, only: ["unused"])).run

        expect(report.results.map(&:gem_name)).to contain_exactly("alpha", "gamma", "delta")
        expect(report.warnings.grep(/no effect/).map { |warning| warning[/\A\S+/] }).to eq(["Gemfile:1:", "Gemfile:5:"])
      end
    end

    it "is not certain about gems in a Gemfile that cannot be evaluated" do
      stub_installed_gems("alpha" => { "alpha.rb" => "module Alpha\nend\n" })
      severity = lambda do |gemfile|
        with_project("Gemfile" => gemfile, "app.rb" => "puts 1\n") do |dir|
          described_class.new(build_config(dir, only: ["unused"])).run.results.find { |result| result.gem_name == "alpha" }.severity
        end
      end

      expect(severity.call(%(gem "alpha"\n))).to eq(:danger)
      expect(severity.call(%(<<<<<<< HEAD\ngem "alpha"\n=======\ngem "beta"\n>>>>>>> main\n))).to eq(:warning)
      expect(severity.call(%(gem "alpha"\ngem "beta", ENV.fetch("GEMXRAY_NOPE")\n))).to eq(:warning)
    end

    it "only runs removal analyzers for a cleanup" do
      with_project(sample_project_files) do |dir|
        report = described_class.new(build_config(dir), cleanup_only: true).run

        expect(report.results.flat_map(&:reason_types).uniq - GemXray::Result::CLEANUP_REASON_TYPES).to be_empty
        expect(report.results).not_to be_empty
        expect(GemXray::SecurityAdvisoryFetcher).not_to have_received(:new)
      end
    end

    it "warns instead of staying silent when advisories are unavailable" do
      fetcher = instance_double(GemXray::SecurityAdvisoryFetcher)
      allow(fetcher).to receive(:fetch).and_raise(GemXray::SecurityAdvisoryFetcher::UnavailableError, "nothing was checked")
      allow(GemXray::SecurityAdvisoryFetcher).to receive(:new).and_return(fetcher)

      with_project(sample_project_files) do |dir|
        report = described_class.new(build_config(dir, only: ["security"])).run

        expect(report.results).to be_empty
        expect(report.warnings).to include("nothing was checked")
      end
    end

    it "returns empty results for a minimal project with no issues" do
      with_project(
        "Gemfile" => <<~RUBY,
          source "https://rubygems.org"

          gem "rails", "~> 7.1"
        RUBY
        "Gemfile.lock" => <<~LOCK,
          GEM
            remote: https://rubygems.org/
            specs:
              rails (7.1.3)

          PLATFORMS
            ruby

          DEPENDENCIES
            rails (~> 7.1)

          RUBY VERSION
             ruby 3.2.2p53

          BUNDLED WITH
             2.5.10
        LOCK
        "config/application.rb" => 'require "rails"'
      ) do |dir|
        config = build_config(dir, only: ["redundant"])
        report = described_class.new(config).run

        expect(report.results).to be_empty
      end
    end
  end
end
