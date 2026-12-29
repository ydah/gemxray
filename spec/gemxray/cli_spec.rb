# frozen_string_literal: true

require "stringio"

RSpec.describe GemXray::CLI do
  before do
    security_fetcher = instance_double(GemXray::SecurityAdvisoryFetcher, fetch: [])
    allow(GemXray::SecurityAdvisoryFetcher).to receive(:new).and_return(security_fetcher)
    stub_installed_gems({ "net-imap" => { "net/imap.rb" => "module Net\n  class IMAP\n  end\nend\n" } }, [], "0.4.9")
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

  def build_report(results, warnings: [])
    GemXray::Report.new(
      version: GemXray::VERSION,
      ruby_version: "3.2.2",
      rails_version: "7.1.3",
      scanned_at: "2026-01-01T00:00:00+00:00",
      results: results,
      warnings: warnings
    )
  end

  def build_result(gem_name:, severity:)
    GemXray::Result.new(
      gem_name: gem_name,
      reasons: [GemXray::Result::Reason.new(type: :unused, detail: "unused", severity: severity)],
      severity: severity
    )
  end

  describe "in a terminal" do
    def scan_output(tty:, no_color: nil)
      scanner = instance_double(GemXray::Scanner, run: build_report([build_result(gem_name: "rack", severity: :danger)]))
      allow(GemXray::Scanner).to receive(:new).and_return(scanner)
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("TERM").and_return("xterm")
      allow(ENV).to receive(:[]).with("NO_COLOR").and_return(no_color)
      out, err = Array.new(2) { StringIO.new.tap { |io| allow(io).to receive(:tty?).and_return(tty) } }
      described_class.start(["scan"], out: out, err: err)
      [out.string, err.string]
    end

    it "adds the full list to the job summary of GitHub Actions" do
    with_project("Gemfile" => "") do |dir|
      summary = File.join(dir, "summary.md")
      stub_const("ENV", ENV.to_h.merge("GITHUB_STEP_SUMMARY" => summary))
      report = build_report([build_result(gem_name: "foo", severity: :danger)])
      allow(GemXray::Scanner).to receive(:new).and_return(instance_double(GemXray::Scanner, run: report))
      scan = ->(format) { described_class.start(["scan", "--format", format, "--gemfile", File.join(dir, "Gemfile")], out: StringIO.new, err: StringIO.new) }

      scan.call("json")
      expect(File).not_to exist(summary)

      File.write(summary, "earlier\n")
      scan.call("github")
      expect(File.read(summary)).to start_with("earlier\n").and include("| danger | foo (unused) |")
    end
  end

  it "colors the severity and shows that a scan is running" do
      out, err = scan_output(tty: true)

      expect(out).to include("\e[31m[DANGER]\e[0m rack")
      expect(err).to eq("Scanning...\r\e[K")
    end

    it "prints plain text to files and when NO_COLOR is set" do
      [scan_output(tty: false), scan_output(tty: true, no_color: "1")].each do |out, err|
        expect(out).to include("[DANGER] rack")
        expect(out + err).not_to include("\e", "Scanning")
      end
    end
  end

  it "returns 1 for scan --ci when findings are present" do
    with_project(sample_project_files) do |project_dir|
      code = described_class.start(
        ["scan", "--ci", "--gemfile", File.join(project_dir, "Gemfile")],
        out: StringIO.new,
        err: StringIO.new,
        stdin: StringIO.new
      )

      expect(code).to eq(1)
    end
  end

  it "uses ci settings from config to decide scan exit status" do
    with_project(
      sample_project_files.merge(
        ".gemxray.yml" => <<~YAML
          ci: true
          ci_fail_on: danger
        YAML
      )
    ) do |project_dir|
      code = described_class.start(
        [
          "scan",
          "--gemfile", File.join(project_dir, "Gemfile"),
          "--config", File.join(project_dir, ".gemxray.yml")
        ],
        out: StringIO.new,
        err: StringIO.new,
        stdin: StringIO.new
      )

      expect(code).to eq(1)
    end
  end

  it "fails an incomplete scan with --strict" do
    with_project("Gemfile" => %(source "https://rubygems.org"\n)) do |project_dir|
      out = StringIO.new
      codes = [[], ["--strict"]].map do |options|
        described_class.start(["scan", "--ci", *options, "--only", "security", "--gemfile", File.join(project_dir, "Gemfile")],
                              out: out, err: StringIO.new, stdin: StringIO.new)
      end

      expect(codes).to eq([0, 1])
      # An unknown option exits with 1 as well, but without a report.
      expect(out.string.scan("No issues found").length).to eq(2)
    end
  end

  it "returns 0 for scan --ci --fail-on danger when only warning findings are reported" do
    with_project(sample_project_files) do |project_dir|
      scanner = instance_double(
        GemXray::Scanner,
        run: build_report([build_result(gem_name: "awesome_print", severity: :warning)])
      )

      allow(GemXray::Scanner).to receive(:new).and_return(scanner)

      code = described_class.start(
        ["scan", "--ci", "--fail-on", "danger", "--gemfile", File.join(project_dir, "Gemfile")],
        out: StringIO.new,
        err: StringIO.new,
        stdin: StringIO.new
      )

      expect(code).to eq(0)
    end
  end

  it "renders scan results as json" do
    with_project(sample_project_files) do |project_dir|
      out = StringIO.new
      err = StringIO.new
      code = described_class.start(
        ["scan", "--format", "json", "--gemfile", File.join(project_dir, "Gemfile")],
        out: out,
        err: err,
        stdin: StringIO.new
      )

      payload = JSON.parse(out.string)

      expect(code).to eq(0)
      expect(payload.fetch("warnings")).to include(/failed lookups on rubygems.org/)
      expect(err.string).to include("Warning: results may be incomplete")
      expect(payload.fetch("results").map { |item| item.fetch("gem_name") }).to include("net-imap")
    end
  end

  it "supports clean --auto-fix --dry-run without mutating the Gemfile" do
    with_project(sample_project_files) do |project_dir|
      gemfile_path = File.join(project_dir, "Gemfile")
      before = File.read(gemfile_path)
      out = StringIO.new

      code = described_class.start(
        ["clean", "--auto-fix", "--dry-run", "--gemfile", gemfile_path],
        out: out,
        err: StringIO.new,
        stdin: StringIO.new
      )

      expect(code).to eq(0)
      expect(out.string).to include("net-imap")
      expect(out.string).to include("@@ Gemfile:")
      expect(out.string).to include('-gem "net-imap"', "Would remove: net-imap")
      expect(out.string).not_to include("Removed:")
      expect(File.read(gemfile_path)).to eq(before)
    end
  end

  it "prints top-level help for --help without treating it as an error" do
    out = StringIO.new
    err = StringIO.new

    code = described_class.start(["--help"], out: out, err: err, stdin: StringIO.new)

    expect(code).to eq(0)
    expect(out.string).to include("gemxray [COMMAND] [OPTIONS]")
    expect(err.string).to eq("")
  end

  it "prints command help for scan --help without treating it as an error" do
    out = StringIO.new
    err = StringIO.new

    code = described_class.start(["scan", "--help"], out: out, err: err, stdin: StringIO.new)

    expect(code).to eq(0)
    expect(out.string).to include("Usage: gemxray scan [options]")
    expect(out.string).to include("security")
    expect(out.string).to include("deprecated")
    expect(out.string).to include("unmaintained")
    expect(err.string).to eq("")
  end

  it "reports only gems that changed since a revision" do
    result = ->(name) { GemXray::Result.new(gem_name: name, gemfile_line: 1, reasons: [], severity: :danger) }
    report = GemXray::Report.new(version: "1", ruby_version: "3.4", rails_version: nil, scanned_at: "now", results: %w[old new unused].map(&result))
    allow(GemXray::Scanner).to receive(:new).and_return(instance_double(GemXray::Scanner, run: report))
    names = ["new", *("a".."j")]
    allow(GemXray::ChangedGems).to receive(:new).with(anything, "main")
                                                .and_return(instance_double(GemXray::ChangedGems, names: names, select: report.results.last(2), removed_gems: []))
    allow(GemXray::ChangedGems.new(nil, "main")).to receive(:changed?) { |finding| finding.gem_name == "new" }

    with_project("Gemfile" => "") do |dir|
      out = StringIO.new
      err = StringIO.new
      code = described_class.start(["scan", "--since", "main", "--ci", "--format", "json", "--gemfile", File.join(dir, "Gemfile")], out: out, err: err)

      expect(code).to eq(1)
      expect(JSON.parse(out.string).fetch("results").map { |finding| finding.fetch("gem_name") }).to eq(%w[new unused])
      expect(err.string).to eq("Changed since main: a, b, c, d, e, f, g, h, i, j, and 1 more. Also affected: unused. Findings for other gems, not shown: 1\n")
    end
  end

  it "names the backup and the next step after a cleanup" do
    project = { "Gemfile" => %(gem "alpha"\n), "Gemfile.lock" => "GEM\n  specs:\n    alpha (1.0.0)\n\nDEPENDENCIES\n  alpha\n", "app.rb" => "puts 1\n" }
    stub_installed_gems("alpha" => { "alpha.rb" => "module Alpha\nend\n" })
    clean = lambda do |*arguments, within: nil|
      with_project(project) do |dir|
        out = StringIO.new
        err = StringIO.new
        run = -> { described_class.start(["clean", "--only", "unused", "--auto-fix", "--gemfile", File.join(dir, "Gemfile"), *arguments], out: out, err: err) }
        FileUtils.mkdir_p(File.join(dir, "lib"))
        within ? Dir.chdir(File.join(dir, within)) { run.call } : run.call
        (out.string + err.string).gsub("#{dir}/", "")
      end
    end

    expect(clean.call(within: ".")).to end_with("Backup: Gemfile.bak\nNext: run `bundle install` to update Gemfile.lock\n")
    expect(clean.call(within: "lib")).to end_with("Next: run `bundle install` to update Gemfile.lock\n")
    project["engine/Gemfile"] = ""
    expect(clean.call(within: "engine")).to match(%r{^Next: run `bundle install --gemfile (?:\.\./)?Gemfile` to update Gemfile\.lock$})
    # Bundler would not find the Gemfile from here.
    expect(clean.call).to end_with("Backup: Gemfile.bak\nNext: run `bundle install --gemfile Gemfile` to update Gemfile.lock\n")
    expect(clean.call("--dry-run")).not_to match(/Backup|Next/)
    expect(clean.call("--dry-run", "--comment")).to match(/^\+# .*alpha/)
    expect(clean.call).to include("Candidates: alpha\nRemoved: alpha\n")
    allow_any_instance_of(GemXray::Editors::GemfileEditor).to receive(:bundle_install!).and_raise(GemXray::Error, "bundle install failed")
    expect(clean.call("--bundle")).to end_with("Backup: Gemfile.bak\nError: bundle install failed\n")
  end

  it "does not treat security-only findings as clean targets" do
    with_project(
      "Gemfile" => <<~RUBY
        source "https://rubygems.org"

        gem "rack"
      RUBY
    ) do |project_dir|
      gemfile_path = File.join(project_dir, "Gemfile")
      report = build_report(
        [
          GemXray::Result.new(
            gem_name: "rack",
            gemfile_line: 3,
            reasons: [
              GemXray::Result::Reason.new(
                type: :security_vulnerability,
                detail: "rack 2.0.8 is affected by CVE-2020-8161",
                severity: :danger
              )
            ],
            severity: :danger
          )
        ]
      )
      scanner = instance_double(GemXray::Scanner, run: report)
      allow(GemXray::Scanner).to receive(:new).and_return(scanner)

      out = StringIO.new
      code = described_class.start(
        ["clean", "--auto-fix", "--gemfile", gemfile_path],
        out: out,
        err: StringIO.new,
        stdin: StringIO.new
      )

      expect(code).to eq(0)
      expect(out.string).to include("No removable gems were selected.")
      expect(File.read(gemfile_path)).to include('gem "rack"')
    end
  end

  it "does not treat deprecated-only findings as clean targets" do
    with_project(
      "Gemfile" => <<~RUBY
        source "https://rubygems.org"

        gem "old_gem"
      RUBY
    ) do |project_dir|
      gemfile_path = File.join(project_dir, "Gemfile")
      report = build_report(
        [
          GemXray::Result.new(
            gem_name: "old_gem",
            gemfile_line: 3,
            reasons: [
              GemXray::Result::Reason.new(
                type: :deprecated_yanked,
                detail: "old_gem 1.0.0 has been yanked from RubyGems",
                severity: :danger
              )
            ],
            severity: :danger
          )
        ]
      )
      scanner = instance_double(GemXray::Scanner, run: report)
      allow(GemXray::Scanner).to receive(:new).and_return(scanner)

      out = StringIO.new
      code = described_class.start(
        ["clean", "--auto-fix", "--gemfile", gemfile_path],
        out: out,
        err: StringIO.new,
        stdin: StringIO.new
      )

      expect(code).to eq(0)
      expect(out.string).to include("No removable gems were selected.")
      expect(File.read(gemfile_path)).to include('gem "old_gem"')
    end
  end

  it "does not treat unmaintained-only findings as clean targets" do
    with_project(
      "Gemfile" => <<~RUBY
        source "https://rubygems.org"

        gem "stale_gem"
      RUBY
    ) do |project_dir|
      gemfile_path = File.join(project_dir, "Gemfile")
      report = build_report(
        [
          GemXray::Result.new(
            gem_name: "stale_gem",
            gemfile_line: 3,
            reasons: [
              GemXray::Result::Reason.new(
                type: :unmaintained,
                detail: "source repository appears unmaintained",
                severity: :warning
              )
            ],
            severity: :warning
          )
        ]
      )
      scanner = instance_double(GemXray::Scanner, run: report)
      allow(GemXray::Scanner).to receive(:new).and_return(scanner)

      out = StringIO.new
      code = described_class.start(
        ["clean", "--gemfile", gemfile_path],
        out: out,
        err: StringIO.new,
        stdin: StringIO.new
      )

      expect(code).to eq(0)
      expect(out.string).to include("No removable gems were selected.")
      expect(File.read(gemfile_path)).to include('gem "stale_gem"')
    end
  end

  it "explains each candidate and does not remove a gem together with the one that brings it in" do
    files = {
      "Gemfile" => %(source "https://rubygems.org"\ngem "sinatra"\ngem "rack"\n),
      "Gemfile.lock" => <<~LOCK
        GEM
          remote: https://rubygems.org/
          specs:
            rack (3.0.0)
            sinatra (4.0.0)
              rack (>= 3.0.0)

        PLATFORMS
          ruby

        DEPENDENCIES
          rack
          sinatra
      LOCK
    }
    with_project(files.merge("lib/app.rb" => %(require "rack"\n))) do |project_dir|
      out = StringIO.new
      gemfile = File.join(project_dir, "Gemfile")
      described_class.start(["clean", "--gemfile", gemfile], out: out, err: StringIO.new, stdin: StringIO.new("y\ny\n"))

      expect(out.string).to match(%r{\[2/2\] rack \(redundant\) \S*Gemfile:3$})
      expect(out.string).to include("  - already installed as a dependency of sinatra\n" \
                                    "  - your project uses it directly, so this may be intentional\nRemove rack")
      expect(out.string.scan(/Kept: .*/)).to eq(["Kept: rack (sinatra, which brings it in, is being removed)"])
      expect(File.read(gemfile)).to eq(%(source "https://rubygems.org"\ngem "rack"\n))
    end
  end

  it "accepts the path of the settings and --no-cache in every command that uses them" do
    with_project("Gemfile" => %(gem "alpha"\n), "settings/x.yml" => "cache_ttl: 1000\n") do |dir|
      commands = [["scan", "--only", "unused"], ["clean", "--only", "unused", "--auto-fix"], %w[why alpha], ["licenses"]]
      loaded = commands.product([[], ["--no-cache"]]).map do |command, options|
        allow(GemXray::Config).to receive(:load).and_wrap_original { |original, *arguments| @config = original.call(*arguments) }
        arguments = [*command, "--gemfile", File.join(dir, "Gemfile"), "--config", File.join(dir, "settings/x.yml"), *options]
        described_class.start(arguments, out: StringIO.new, err: StringIO.new, stdin: StringIO.new)
        [@config.config_path, @config.cache_ttl]
      end

      expect(loaded).to eq([[File.join(dir, "settings/x.yml"), 1000], [File.join(dir, "settings/x.yml"), 0]] * 4)
    end
  end

  it "warns when a command could not look at everything" do
    with_project("Gemfile" => %(gem "alpha"\nraise "x"\n)) do |dir|
      [["scan", "--only", "unused"], ["clean", "--only", "unused", "--auto-fix"], %w[why alpha], ["licenses"]].each do |command|
        err = StringIO.new
        described_class.start([*command, "--gemfile", File.join(dir, "Gemfile")], out: StringIO.new, err: err, stdin: StringIO.new)
        expect(err.string).to match(/^Warning: .*Gemfile/), command.first
      end
    end
  end

  it "leaves out only the analyzers that a gem ignores" do
    with_project(sample_project_files) do |project_dir|
      report = lambda do |ignore|
        config = build_config(project_dir, only: %w[unused redundant], overrides: { "net-imap": { ignore: ignore } })
        GemXray::Scanner.new(config).run.results.find { |result| result.gem_name == "net-imap" }
      end

      expect(report.call(["unused"]).reason_types).to eq([:redundant])
      expect { report.call(["unsued"]) }.to raise_error(GemXray::Error, /unknown analyzer: unsued/)
    end
  end

  it "stops without a backtrace and without changes when it is interrupted at a question" do
    with_project("Gemfile" => %(source "https://rubygems.org"\ngem "awesome_print"\n)) do |dir|
      gemfile = File.join(dir, "Gemfile")
      stdin = instance_double(IO)
      allow(stdin).to receive(:gets).and_raise(Interrupt)
      before = File.read(gemfile)

      expect(described_class.start(["clean", "--only", "unused", "--gemfile", gemfile], out: StringIO.new, err: StringIO.new, stdin: stdin)).to eq(130)
      expect(stdin).to have_received(:gets)
      expect(File.read(gemfile)).to eq(before)
    end
  end

  it "leaves out analyzers given with --except and names unknown ones" do
    with_project(sample_project_files) do |project_dir|
      gemfile = File.join(project_dir, "Gemfile")
      out = StringIO.new
      err = StringIO.new
      described_class.start(["scan", "--gemfile", gemfile, "--only", "unused,redundant", "--except", "redundant"], out: out, err: err)

      expect(out.string).to include("net-imap (unused)")
      expect(described_class.start(["scan", "--gemfile", gemfile, "--only", "unsued"], out: out, err: err)).to eq(1)
      expect(err.string).to include("unknown analyzer: unsued (available: unused, redundant")
    end
  end

  it "asks about each gem until the answer is about all that follow" do
    left = lambda do |answers|
      with_project("Gemfile" => %w[chronic crack rrule].map { |name| "gem \"#{name}\"\n" }.join, "a.rb" => "1") do |project_dir|
        gemfile = File.join(project_dir, "Gemfile")
        stub_installed_gems(%w[chronic crack rrule].to_h { |name| [name, { "#{name}.rb" => "module #{name.capitalize}\nend\n" }] })
        described_class.start(["clean", "--only", "unused", "--gemfile", gemfile], out: StringIO.new, err: StringIO.new, stdin: StringIO.new(answers))
        File.read(gemfile).scan(/gem "(\w+)"/).flatten
      end
    end

    expect(left.call("y\nn\nyes\n")).to eq(["crack"])
    expect(left.call("n\na\n")).to eq(["chronic"])
    expect(left.call("y\nq\n")).to eq(%w[crack rrule])
    expect(left.call("y\n")).to eq(%w[crack rrule])
    expect(left.call("\nno\nx\n")).to eq(%w[chronic crack rrule])
  end

  it "explains the answers only if there is more than one question" do
    output = lambda do |*names|
      with_project("Gemfile" => names.map { |name| "gem \"#{name}\"\n" }.join, "a.rb" => "1") do |project_dir|
        stub_installed_gems(names.to_h { |name| [name, { "#{name}.rb" => "module #{name.capitalize}\nend\n" }] })
        out = StringIO.new
        described_class.start(["clean", "--only", "unused", "--gemfile", File.join(project_dir, "Gemfile")], out: out, err: StringIO.new, stdin: StringIO.new("n\nn\n"))
        out.string
      end
    end

    expect(output.call("chronic")).to start_with("[1/1] chronic")
    expect(output.call("chronic", "crack")).to start_with("y: remove, a: remove this gem and all that follow")
  end

  it "scans when no command is given" do
    with_project("Gemfile" => "") do |project_dir|
      out = StringIO.new

      expect(Dir.chdir(project_dir) { described_class.start([], out: out, err: StringIO.new, stdin: StringIO.new) }).to eq(0)
      expect(out.string).to include("No issues found.")
    end
  end

  it "creates no pull request without anything to remove" do
    with_project("Gemfile" => "") do |project_dir|
      expect(GemXray::Editors::GithubPr).not_to receive(:new)
      err = StringIO.new

      expect(described_class.start(["pr", "--gemfile", File.join(project_dir, "Gemfile")], out: StringIO.new, err: err, stdin: StringIO.new)).to eq(1)
      expect(err.string).to end_with("Error: no PR candidates were found\n")
    end
  end

  it "rejects unknown commands instead of scanning" do
    err = StringIO.new

    expect(described_class.start(["sacn"], out: StringIO.new, err: err, stdin: StringIO.new)).to eq(1)
    expect(err.string).to include("unknown command: sacn")
  end

  it "prints its version" do
    out = StringIO.new

    expect(described_class.start(["version"], out: out, err: StringIO.new, stdin: StringIO.new)).to eq(0)
    expect(out.string).to eq("#{GemXray::VERSION}\n")
  end

  it "prints the options of the command after help" do
    help = lambda do |*argv|
      out = StringIO.new
      expect(described_class.start(argv, out: out, err: StringIO.new, stdin: StringIO.new)).to eq(0)
      out.string
    end

    expect(help.call("help", "scan")).to eq(help.call("scan", "--help"))
    %w[scan clean pr why licenses init].each { |command| expect(help.call("help", command)).to start_with("Usage: gemxray #{command} ") }
    expect(help.call("help")).to eq(help.call("help", "--help")).and eq(help.call("help", "version")).and include("Commands:")
    expect(described_class.start(%w[help sacn], out: StringIO.new, err: StringIO.new, stdin: StringIO.new)).to eq(1)
  end

  it "rejects unexpected arguments and lists the values of an option" do
    with_project("Gemfile" => "") do |project_dir|
      gemfile = File.join(project_dir, "Gemfile")
      {
        ["scan", "typo"] => /unexpected argument: typo$/,
        ["scan", gemfile] => /unexpected argument: .*Gemfile \(use --gemfile to name another Gemfile\)/,
        ["licenses", "--gemfile", gemfile, "typo"] => /unexpected argument: typo$/,
        ["scan", "--severity=high"] => /invalid argument: --severity=high\n.*\(info, warning, danger\)/,
        ["scan", "-f", "jsn"] => /invalid argument: -f jsn\n.*\(terminal, json,/
      }.each do |argv, message|
        err = StringIO.new

        expect(described_class.start(argv, out: StringIO.new, err: err, stdin: StringIO.new)).to eq(1)
        expect(err.string).to match(message)
      end
    end
  end

  it "names the help of the command after a wrong option" do
    errors = [%w[licenses --bogus], %w[--bogus]].map do |argv|
      err = StringIO.new
      expect(described_class.start(argv, out: StringIO.new, err: err, stdin: StringIO.new)).to eq(1)
      err.string
    end

    expect(errors).to match(%w[licenses scan].map { |command| /\AError: invalid option: --bogus\n(.*\n)*Run "gemxray help #{command}" to list the options\.\n\z/ })
  end

  it "explains that the Gemfile is missing" do
    err = StringIO.new
    code = described_class.start(["scan", "--gemfile", "/nonexistent/Gemfile"], out: StringIO.new, err: err, stdin: StringIO.new)

    expect(code).to eq(1)
    expect(err.string).to eq("Error: Gemfile not found: #{File.expand_path('/nonexistent/Gemfile')}\n")
  end

  it "explains that a file may not be read" do
    allow(GemXray::Config).to receive(:load).and_raise(Errno::EACCES.new("Gemfile", "rb_sysopen"))
    err = StringIO.new

    expect(described_class.start(["scan"], out: StringIO.new, err: err)).to eq(1)
    expect(err.string).to eq("Error: Permission denied - Gemfile\n")
  end

  it "writes a starter config with init" do
    with_project("Gemfile" => 'source "https://rubygems.org"') do |project_dir|
      out = StringIO.new
      err = StringIO.new

      Dir.chdir(project_dir) do
        code = described_class.start(["init"], out: out, err: err, stdin: StringIO.new)

        expect(code).to eq(0)
        expect(File.read(File.join(project_dir, ".gemxray.yml"))).to eq(GemXray::Config::TEMPLATE)
      end

      expect(out.string).to include("created .gemxray.yml")
      expect(err.string).to eq("")
    end
  end

  it "leaves an existing config alone unless it is told to replace it" do
    with_project(".gemxray.yaml" => "whitelist: [rack]\n") do |project_dir|
      init = ->(*options) { described_class.start(["init", *options], out: StringIO.new, err: @err = StringIO.new, stdin: StringIO.new) }
      Dir.chdir(project_dir) do
        expect([init.call, @err.string, Dir.children(".")]).to eq([1, "Error: .gemxray.yaml already exists\n", [".gemxray.yaml"]])
        expect([init.call("--force"), init.call, @err.string]).to eq([0, 1, "Error: .gemxray.yml already exists\n"])
      end
    end
  end

  it "lists licenses for all gems in terminal format" do
    with_project(sample_project_files) do |project_dir|
      fetcher = instance_double(GemXray::LicenseFetcher)
      allow(GemXray::LicenseFetcher).to receive(:new).and_return(fetcher)
      allow(fetcher).to receive(:fetch).and_return(
        GemXray::LicenseFetcher::GemLicenseInfo.new(
          name: "rails", version: "7.1.3", licenses: ["MIT"], source: :local, homepage: nil
        )
      )

      out = StringIO.new
      code = described_class.start(
        ["licenses", "--gemfile", File.join(project_dir, "Gemfile")],
        out: out,
        err: StringIO.new,
        stdin: StringIO.new
      )

      expect(code).to eq(0)
      expect(out.string).to include("Gem")
      expect(out.string).to include("License(s)")
      expect(out.string).to include("MIT")
      expect(out.string).to end_with("\nTotal: 5 gems\n")
    end
  end

  it "lists the licenses of the locked versions in aligned columns" do
    lockfile = "GEM\n  remote: https://rubygems.org/\n  specs:\n    a-gem-with-a-long-name (1.0.0.beta1)\n    ox (2.14.0)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  a-gem-with-a-long-name\n  ox\n"
    with_project("Gemfile" => %(gem "a-gem-with-a-long-name"\ngem "ox", "~> 2.0"\n), "Gemfile.lock" => lockfile) do |project_dir|
      fetcher = instance_double(GemXray::LicenseFetcher)
      allow(GemXray::LicenseFetcher).to receive(:new).and_return(fetcher)
      allow(fetcher).to receive(:fetch) do |name, version:, **|
        GemXray::LicenseFetcher::GemLicenseInfo.new(name: name, version: version, licenses: ["MIT"], source: :local, homepage: nil)
      end
      out = StringIO.new
      described_class.start(["licenses", "--gemfile", File.join(project_dir, "Gemfile")], out: out, err: StringIO.new, stdin: StringIO.new)

      expect(out.string).to eq(<<~TEXT)
        Gem                     Version      License(s)
        ----------------------  -----------  --------------------
        a-gem-with-a-long-name  1.0.0.beta1  MIT
        ox                      2.14.0       MIT

        Total: 2 gems
      TEXT

      File.write(File.join(project_dir, "Gemfile"), %(gem "ox"\n))
      out = StringIO.new
      described_class.start(["licenses", "--gemfile", File.join(project_dir, "Gemfile")], out: out, err: StringIO.new, stdin: StringIO.new)
      expect(out.string).to eq("Gem   Version  License(s)\n----  -------  --------------------\nox    2.14.0   MIT\n\nTotal: 1 gem\n")
    end
  end

  it "lists the licenses of dependencies on request" do
    names = lambda do |files, *options|
      with_project(files) do |project_dir|
        out = StringIO.new
        err = StringIO.new
        code = described_class.start(["licenses", "--format", "json", "--gemfile", File.join(project_dir, "Gemfile"), *options], out: out, err: err)
        code.zero? ? JSON.parse(out.string).map { |entry| entry["name"] } : err.string
      end
    end

    expect(names.call(sample_project_files)).to include("rails", "mail")
    expect(names.call(sample_project_files)).not_to include("actionmailer")
    expect(names.call(sample_project_files, "--all")).to include("rails", "mail", "actionmailer")
    expect(names.call({ "Gemfile" => %(gem "rails"\n) }, "--all")).to include("--all needs a lockfile")
  end

  it "lists licenses as csv, which a spreadsheet must not run" do
    with_project("Gemfile" => %(gem "a"\ngem "b"\ngem "c"\n)) do |project_dir|
      fetcher = instance_double(GemXray::LicenseFetcher)
      allow(GemXray::LicenseFetcher).to receive(:new).and_return(fetcher)
      infos = { "a" => ["1.0", %w[MIT Ruby], "https://example.test/a,b"], "b" => [nil, [], nil], "c" => ["2.0", [%( =HYPERLINK("x")\nz)], "@SUM(1)"] }
      allow(fetcher).to receive(:fetch) do |name, **|
        version, licenses, homepage = infos.fetch(name)
        GemXray::LicenseFetcher::GemLicenseInfo.new(name: name, version: version, licenses: licenses, source: :local, homepage: homepage)
      end
      out = StringIO.new

      expect(described_class.start(["licenses", "--format", "csv", "--gemfile", File.join(project_dir, "Gemfile")], out: out, err: StringIO.new)).to eq(0)
      expect(out.string).to eq(<<~CSV)
        name,version,licenses,source,homepage
        a,1.0,MIT | Ruby,local,"https://example.test/a,b"
        b,,,local,
        c,2.0,"'=HYPERLINK(""x"") z",local,'@SUM(1)
      CSV
    end
  end

  it "writes a software bill of materials with all gems of the lockfile" do
    lock = <<~LOCK
      GIT
        remote: https://github.com/Example/Forked.git
        revision: 0123456789012345678901234567890123456789
        specs:
          forked (2.0)

      PATH
        remote: .
        specs:
          own (0.1)
            runtime

      GEM
        remote: https://gems.example.com/
        specs:
          in_house (1.0)

      GEM
        remote: https://rubygems.org/
        specs:
          direct (1.0)
            shared (>= 1)
          runtime (1.0)
          compiler (1.0)
          shared (1.5)
            compiler
          shared (1.5-x86_64-linux)
          tester (3.0)
            helper
            shared
          helper (1.0)
          helper (1.0-x86_64-linux)

      PLATFORMS
        ruby
        x86_64-linux

      DEPENDENCIES
        direct
        forked!
        in_house!
        own!
        java_only
        tester

      CHECKSUMS
        direct (1.0) sha256=#{"a" * 64}
        forked (2.0)
        helper (1.0) sha256=#{"b" * 64}
        helper (1.0-x86_64-linux) sha256=#{"c" * 64}
        shared (1.4) sha256=#{"d" * 64}
    LOCK
    gemfile = <<~RUBY
      source "https://rubygems.org"
      gemspec
      gem "direct"
      gem "forked", github: "Example/Forked"
      gem "in_house", source: "https://gems.example.com"
      gem "tester", group: :test
      gem "java_only", platforms: :jruby
      eval_gemfile "more.gemfile"
    RUBY
    gemspec = %(Gem::Specification.new { |s| s.name = "own"; s.version = "0.1"; s.summary = "x"; s.authors = ["x"]; s.add_dependency "runtime" }\n)
    infos = {
      "direct" => [["MIT OR GPL-2.0-only WITH Classpath-exception-2.0"], "https://example.test/direct"], "shared" => [["MIT", "Our own terms"], "https://example.test/a b"],
      "helper" => [["MIT OR Whatever"], nil], "runtime" => [["Apache-2.0+ OR (MIT AND Ruby)"], nil], "tester" => [["MIT OR Ruby", "MIT"], nil]
    }
    with_project("Gemfile" => gemfile, "own.gemspec" => gemspec, "Gemfile.lock" => lock, "more.gemfile" => %(gem "direct"\n)) do |project_dir|
      fetcher = instance_double(GemXray::LicenseFetcher)
      allow(GemXray::LicenseFetcher).to receive(:new).and_return(fetcher)
      allow(fetcher).to receive(:fetch) do |name, **|
        licenses, homepage = infos.fetch(name, [[], nil])
        GemXray::LicenseFetcher::GemLicenseInfo.new(name: name, version: "9", licenses: licenses, source: :local, homepage: homepage)
      end
      out = StringIO.new

      expect(described_class.start(["licenses", "--format", "cyclonedx", "--gemfile", File.join(project_dir, "Gemfile")], out: out, err: StringIO.new)).to eq(0)
      File.write(ENV["BOM"], out.string) if ENV["BOM"]
      bom = JSON.parse(out.string, symbolize_names: true)
      components = bom[:components].to_h { |component| [component[:name], component] }

      expect(bom).to include(bomFormat: "CycloneDX", specVersion: "1.6")
      expect(bom[:components].length).to eq(components.length)
      expect(out.string).not_to include("null")
      expect(bom[:metadata][:component]).to include(name: File.basename(project_dir))
      expect(components.transform_values { |component| component.values_at(:version, :scope, :purl) }).to eq(
        "direct" => ["1.0", "required", "pkg:gem/direct@1.0"], "compiler" => ["1.0", "required", "pkg:gem/compiler@1.0"], "forked" => ["2.0", "required", "pkg:github/example/forked@0123456789012345678901234567890123456789"],
        "helper" => ["1.0", "excluded", "pkg:gem/helper@1.0"], "in_house" => ["1.0", "required", nil], "runtime" => ["1.0", "required", "pkg:gem/runtime@1.0"],
        "shared" => ["1.5", "required", "pkg:gem/shared@1.5"], "tester" => ["3.0", "excluded", "pkg:gem/tester@3.0"]
      )
      expect(components.transform_values { |component| component[:licenses] }.compact).to eq(
        "direct" => [{ expression: "MIT OR GPL-2.0-only WITH Classpath-exception-2.0" }], "helper" => [{ license: { name: "MIT OR Whatever" } }],
        "runtime" => [{ expression: "Apache-2.0+ OR (MIT AND Ruby)" }], "tester" => [{ license: { name: "MIT OR Ruby" } }, { license: { id: "MIT" } }],
        "shared" => [{ license: { id: "MIT" } }, { license: { name: "Our own terms" } }]
      )
      expect(components.filter_map { |name, component| name if component[:externalReferences] }).to eq(["direct"])
      expect(components.transform_values { |component| component[:hashes] }.compact).to eq("direct" => [{ alg: "SHA-256", content: "a" * 64 }])
      expect(bom[:dependencies].to_h { |item| [item[:ref], item[:dependsOn]] }).to include(
        "project" => contain_exactly("direct@1.0", "forked@2.0", "in_house@1.0", "runtime@1.0", "tester@3.0"),
        "direct@1.0" => ["shared@1.5"], "tester@3.0" => contain_exactly("helper@1.0", "shared@1.5"), "shared@1.5" => ["compiler@1.0"]
      )
    end
  end

  it "needs a lockfile for a software bill of materials" do
    with_project("Gemfile" => %(gem "rails"\n)) do |project_dir|
      err = StringIO.new

      expect(described_class.start(["licenses", "--format", "cyclonedx", "--gemfile", File.join(project_dir, "Gemfile")], out: StringIO.new, err: err)).to eq(1)
      expect(err.string).to include("--format cyclonedx needs a lockfile, run bundle lock first")
    end
  end

  it "lists licenses as json" do
    with_project(sample_project_files) do |project_dir|
      fetcher = instance_double(GemXray::LicenseFetcher)
      allow(GemXray::LicenseFetcher).to receive(:new).and_return(fetcher)
      allow(fetcher).to receive(:fetch).and_return(
        GemXray::LicenseFetcher::GemLicenseInfo.new(
          name: "rails", version: "7.1.3", licenses: ["MIT"], source: :local, homepage: nil
        )
      )

      out = StringIO.new
      code = described_class.start(
        ["licenses", "--format", "json", "--gemfile", File.join(project_dir, "Gemfile")],
        out: out,
        err: StringIO.new,
        stdin: StringIO.new
      )

      expect(code).to eq(0)
      payload = JSON.parse(out.string)
      expect(payload).to be_an(Array)
      expect(payload.first["licenses"]).to eq(["MIT"])
    end
  end

  it "passes PR options through and reports multiple pull requests" do
    with_project(sample_project_files) do |project_dir|
      report = instance_double(
        GemXray::Report,
        warnings: [],
        results: [
          GemXray::Result.new(
            gem_name: "net-imap",
            gemfile_line: 5,
            reasons: [GemXray::Result::Reason.new(type: :unused, detail: "unused", severity: :danger)],
            severity: :danger
          ),
          GemXray::Result.new(
            gem_name: "awesome_print",
            gemfile_line: 9,
            reasons: [GemXray::Result::Reason.new(type: :unused, detail: "unused", severity: :warning)],
            severity: :warning
          ),
          GemXray::Result.new(
            gem_name: "rails",
            gemfile_line: 3,
            reasons: [GemXray::Result::Reason.new(type: :redundant, detail: "used directly", severity: :info)],
            severity: :info
          )
        ]
      )
      scanner = instance_double(GemXray::Scanner, run: report)
      editor = instance_double(
        GemXray::Editors::GithubPr, warnings: [],
        create: {
          branch: "gemxray/cleanup-20260327-net-imap",
          pr_url: "https://example.test/pr/1",
          pull_requests: [
            { gem_name: "net-imap", pr_url: "https://example.test/pr/1", branch: "gemxray/cleanup-20260327-net-imap" },
            { gem_name: "awesome_print", pr_url: "https://example.test/pr/2", branch: "gemxray/cleanup-20260327-awesome-print" }
          ]
        }
      )
      out = StringIO.new
      err = StringIO.new

      allow(GemXray::Scanner).to receive(:new).and_return(scanner)
      allow(GemXray::Editors::GithubPr).to receive(:new).and_return(editor)

      code = described_class.start(
        ["pr", "--gemfile", File.join(project_dir, "Gemfile"), "--per-gem", "--no-bundle"],
        out: out,
        err: err,
        stdin: StringIO.new
      )

      expect(code).to eq(0)
      expect(editor).to have_received(:create).with(
        report.results.first(2),
        per_gem: true,
        bundle_install: false,
        comment: false
      )
      expect(out.string).to include("Left out: rails (severity info;")
      expect(out.string).to include("Created 2 PRs:")
      expect(out.string).to include("net-imap: https://example.test/pr/1")
      expect(out.string).to include("awesome_print: https://example.test/pr/2")
      expect(err.string).to eq("")
    end
  end

  it "names the branch of a single pull request and passes on all warnings" do
    with_project(sample_project_files) do |project_dir|
      reason = GemXray::Result::Reason.new(type: :unused, detail: "unused", severity: :danger)
      report = build_report([GemXray::Result.new(gem_name: "net-imap", gemfile_line: 5, reasons: [reason])], warnings: ["incomplete scan"])
      editor = instance_double(GemXray::Editors::GithubPr, warnings: ["no labels"], create: { branch: "cleanup", pr_url: "https://example.test/pr/1", pull_requests: [{}] })
      allow(GemXray::Scanner).to receive(:new).and_return(instance_double(GemXray::Scanner, run: report))
      allow(GemXray::Editors::GithubPr).to receive(:new).and_return(editor)
      out = StringIO.new
      err = StringIO.new

      expect(described_class.start(["pr", "--comment", "--gemfile", File.join(project_dir, "Gemfile")], out: out, err: err, stdin: StringIO.new)).to eq(0)
      expect(editor).to have_received(:create).with(report.results, per_gem: false, bundle_install: true, comment: true)
      expect(out.string).to eq("Branch: cleanup\nPR: https://example.test/pr/1\n")
      expect(err.string).to include("incomplete scan").and include("no labels")
    end
  end
end
