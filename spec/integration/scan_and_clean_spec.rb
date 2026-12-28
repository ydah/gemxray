# frozen_string_literal: true

require "stringio"

RSpec.describe "scan and clean integration" do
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

  it "scans a fixture project and applies clean in dry-run mode with previews" do
    with_project(sample_project_files) do |project_dir|
      gemfile_path = File.join(project_dir, "Gemfile")
      scan_out = StringIO.new
      clean_out = StringIO.new

      scan_code = GemXray::CLI.start(
        ["scan", "--format", "json", "--gemfile", gemfile_path],
        out: scan_out,
        err: StringIO.new,
        stdin: StringIO.new
      )
      clean_code = GemXray::CLI.start(
        ["clean", "--auto-fix", "--dry-run", "--gemfile", gemfile_path],
        out: clean_out,
        err: StringIO.new,
        stdin: StringIO.new
      )

      payload = JSON.parse(scan_out.string)

      expect(scan_code).to eq(0)
      expect(clean_code).to eq(0)
      expect(payload.fetch("results").map { |item| item.fetch("gem_name") }).to include("net-imap")
      expect(clean_out.string).to include("@@ Gemfile:")
      expect(File.read(gemfile_path)).to include('gem "net-imap"')
    end
  end

  it "removes entries from evaluated files and every duplicate, but not from files outside of the project" do
    files = {
      "app/Gemfile" => <<~RUBY,
        source "https://rubygems.org"
        gem "twice", platforms: :mri
        gem "twice", platforms: :jruby
        eval_gemfile "gemfiles/extra.rb"
        eval_gemfile "../shared.rb"
      RUBY
      "app/gemfiles/extra.rb" => %(# plugins\ngem "extra"\ngem "kept"\n),
      "app/lib/app.rb" => %(require "kept"\n),
      "shared.rb" => %(gem "shared"\n)
    }
    with_project(files) do |root|
      gemfile = File.join(root, "app/Gemfile")
      out = StringIO.new
      allow(Bundler.ui).to receive(:warn)

      GemXray::CLI.start(["scan", "--only", "unused", "--gemfile", gemfile], out: out, err: StringIO.new)
      expect(out.string).to include("extra (unused) #{root}/app/gemfiles/extra.rb:2", "app/Gemfile:2 #{root}/app/Gemfile:3")

      GemXray::CLI.start(["clean", "--only", "unused", "--gemfile", gemfile], out: out, err: StringIO.new, stdin: StringIO.new("y\n" * 9))
      expect(File.read(gemfile)).not_to include("twice")
      expect(File.read(File.join(root, "app/gemfiles/extra.rb"))).to eq(%(# plugins\ngem "kept"\n))
      expect(File.read(File.join(root, "app/gemfiles/extra.rb.bak"))).to include("extra")
      expect(File.read(File.join(root, "shared.rb"))).to eq(files["shared.rb"])
    end
  end

  it "knows the entries in a file outside of the project, but neither changes them nor sends annotations there" do
    files = { "app/Gemfile" => %(eval_gemfile "../shared.rb"\ngem "own"\n), "app/app.rb" => "puts 1\n",
              "shared.rb" => %(gem "ignored" # gemxray:ignore unused\ngem "shared"\n) }
    with_project(files) do |project_dir|
      root = File.realpath(project_dir)
      run = lambda do |*arguments|
        out = StringIO.new
        err = StringIO.new
        Dir.chdir("#{root}/app") { GemXray::CLI.start([*arguments, "--only", "unused"], out: out, err: err, stdin: StringIO.new("n\n")) }
        expect(err.string).not_to include("no effect")
        out.string
      end
      variables = %w[GITHUB_WORKSPACE CI_PROJECT_DIR GITHUB_STEP_SUMMARY].to_h { |name| [name, ENV.delete(name)] }

      expect(run.call("scan").scan(/^\[\w+\] (.*)/).flatten).to contain_exactly("shared (unused) ../shared.rb:2", "own (unused) Gemfile:2")
      expect(run.call("scan", "--format", "github")).to include("file=Gemfile,title=shared", "file=Gemfile,line=2,endLine=2,title=own")
      # It does not ask about the shared one.
      expect(run.call("clean")).to start_with("Skipped: shared (could not be removed safely; remove by hand)\n[1/1] own")
      expect(File.read("#{root}/shared.rb")).to eq(files["shared.rb"])

      ENV["GITHUB_WORKSPACE"] = root
      expect(run.call("scan", "--format", "github")).to include("file=shared.rb,line=2,endLine=2,title=shared", "file=app/Gemfile,line=2")
    ensure
      variables&.each { |name, value| ENV[name] = value }
    end
  end

  it "leaves an evaluated Gemfile alone that has a lockfile of its own" do
    files = { "Gemfile" => %(gem "both"\n), "common.rb" => %(gem "extra"\n), "app.rb" => "puts 1\n",
              "gemfiles/next.gemfile" => %(eval_gemfile "../Gemfile"\neval_gemfile "../common.rb"\ngem "own"\n) }
    clean = lambda do |more|
      with_project(files.merge(more)) do |root|
        GemXray::CLI.start(["clean", "--only", "unused", "--gemfile", File.join(root, "gemfiles/next.gemfile")],
                           out: StringIO.new, err: StringIO.new, stdin: StringIO.new("y\n" * 9))
        files.keys.grep(/gemfile|common/i).to_h { |path| [path, File.read(File.join(root, path)).scan(/^gem "(\w+)"/).flatten] }
      end
    end

    expect(clean.call({})).to eq("Gemfile" => [], "common.rb" => [], "gemfiles/next.gemfile" => [])
    expect(clean.call("Gemfile.lock" => "GEM\n  specs:\n    both (1.0.0)\n\nDEPENDENCIES\n  both\n"))
      .to eq("Gemfile" => ["both"], "common.rb" => [], "gemfiles/next.gemfile" => [])
  end

  # The state after setup-ruby with bundler-cache, where gemxray itself is installed outside of the bundle.
  it "finds gems in the bundle path of the project" do
    bundle = "vendor/bundle/#{Gem.ruby_engine}/#{Gem.ruby_api_version}"
    files = {
      "Gemfile" => %(source "https://gems.example.com"\ngem "in_house"\n),
      ".bundle/config" => "---\nBUNDLE_PATH: \"vendor/bundle\"\n",
      "app.rb" => "Indoors.open\n",
      "#{bundle}/gems/in_house-1.0/lib/in_house.rb" => "module Indoors\nend\n",
      "#{bundle}/specifications/in_house-1.0.gemspec" => <<~RUBY
        Gem::Specification.new do |s|
          s.name = "in_house"
          s.version = "1.0"
          s.summary = "in_house"
          s.authors = ["example"]
          s.licenses = ["Proprietary-1"]
        end
      RUBY
    }
    with_project(files) do |dir|
      output = lambda do |*command|
        Bundler.with_unbundled_env { Open3.capture2e(RbConfig.ruby, File.join(GemXray.root, "exe/gemxray"), *command, "--gemfile", File.join(dir, "Gemfile")).first }
      end

      expect(output.call("licenses")).to match(/in_house\s+1\.0\s+Proprietary-1/)
      # Only the code of the gem tells the name of this constant.
      expect(output.call("why", "in_house")).to include("app.rb:1: Indoors.open")
    end
  end

  it "inspects gems that Bundler installed from Git" do
    revision = "0123456789abcdef0123456789abcdef01234567"
    checkout = "vendor/bundle/#{Gem.ruby_engine}/#{Gem.ruby_api_version}/bundler/gems/tools-#{revision[0, 12]}"
    files = {
      "Gemfile" => %(source "https://rubygems.org"\ngem "in_git", git: "https://git.example.com/tools.git"\n),
      "Gemfile.lock" => <<~LOCK,
        GIT
          remote: https://git.example.com/tools.git
          revision: #{revision}
          specs:
            in_git (1.0)

        GEM
          remote: https://rubygems.org/
          specs:

        PLATFORMS
          ruby

        DEPENDENCIES
          in_git!
      LOCK
      ".bundle/config" => "---\nBUNDLE_PATH: \"vendor/bundle\"\n",
      "app.rb" => "SurprisingName.call\n",
      "#{checkout}/in_git/lib/in_git.rb" => "module SurprisingName\nend\n",
      "#{checkout}/in_git/in_git.gemspec" => <<~RUBY
        Gem::Specification.new do |s|
          s.name = "in_git"
          s.version = "1.0"
          s.summary = "in_git"
          s.authors = ["example"]
          s.licenses = ["Proprietary-1"]
        end
      RUBY
    }
    with_project(files) do |dir|
      scan, licenses = Bundler.with_unbundled_env do
        [%w[scan --only unused], %w[licenses]].map do |arguments|
          Open3.capture2e(RbConfig.ruby, File.join(GemXray.root, "exe/gemxray"), *arguments, "--gemfile", File.join(dir, "Gemfile")).first
        end
      end

      expect(scan).to include("No issues found")
      expect(licenses).to match(/in_git\s+1\.0\s+Proprietary-1/)
    end
  end

  it "inspects gems in local directories" do
    gemspec = ->(name) { %(Gem::Specification.new { |s| s.name = "#{name}"; s.version = "1.0"; s.summary = s.authors = "x"; s.license = "MIT" }\n) }
    files = {
      "Gemfile" => %(source "https://rubygems.org"\ngem "local_one", path: "engines/one"\ngem "broken", path: "engines/broken"\n),
      "Gemfile.lock" => <<~LOCK,
        PATH
          remote: engines/broken
          specs:
            broken (1.0)

        PATH
          remote: engines/one
          specs:
            local_one (1.0)

        GEM
          remote: https://rubygems.org/
          specs:

        PLATFORMS
          ruby

        DEPENDENCIES
          broken!
          local_one!
      LOCK
      "app.rb" => "SurprisingName.call\n",
      "engines/one/lib/local_one.rb" => "module SurprisingName\nend\n",
      "engines/one/local_one.gemspec" => gemspec.call("local_one"),
      "engines/broken/broken.gemspec" => %(raise "cannot be loaded"\n)
    }
    with_project(files) do |dir|
      git = ->(*arguments) { system("git", "-c", "user.name=x", "-c", "user.email=x@example.com", *arguments, chdir: dir, exception: true, out: File::NULL) }
      git.call("init", "-q")
      git.call("add", "-A")
      git.call("commit", "-q", "-m", "one")
      # To read a lockfile with local directories, Bundler looks for a Gemfile in the current directory and those above.
      elsewhere = Dir.mktmpdir("elsewhere", SPEC_HOME)
      scan, licenses, since = Bundler.with_unbundled_env do
        [%w[scan --only unused], %w[licenses], %w[scan --only unused --since HEAD]].map do |arguments|
          Open3.capture2e(RbConfig.ruby, File.join(GemXray.root, "exe/gemxray"), *arguments, "--gemfile", File.join(dir, "Gemfile"), chdir: elsewhere).first
        end
      end

      expect(scan).not_to include("local_one")
      expect(scan).to include("broken (unused)", "the gem could not be inspected and may not be installed")
      expect(licenses).to match(/local_one\s+1\.0\s+MIT/)
      expect(since).to include("No issues found")
    end
  end

  # A scan makes the gems of the project visible. A library that is only loaded after that could come from there.
  it "loads all libraries at the start, so that no code of the project runs" do
    names = %w[Digest::SHA256 JSON Net::HTTP OpenSSL::SSL Psych Gem::Package Gem::RemoteFetcher Gem::SpecFetcher Ripper URI Zlib]
    code = <<~RUBY
      constants = ARGV.reject do |name|
        name.split("::").inject(Object) { |scope, part| scope.const_defined?(part, false) && !scope.autoload?(part) ? scope.const_get(part, false) : (break) }
      end
      puts "late: \#{constants.join(' ')}"
    RUBY
    output, = Open3.capture2e(RbConfig.ruby, "-I#{File.join(GemXray.root, 'lib')}", "-rgemxray", "-e", code, *names)

    expect(output).to eq("late: \n")
  end

  it "reads non-ASCII files without a locale" do
    files = { "Gemfile" => %(# 日本語\ngem "rake" # 日本語\n), ".gemxray.yml" => "version: 1 # 日本語\n", "lib/a.rb" => "# 日本語\n" }
    with_project(files) do |dir|
      output, status = Open3.capture2e({ "LC_ALL" => "C" }, RbConfig.ruby, File.join(GemXray.root, "exe/gemxray"),
                                       "scan", "--only", "redundant", chdir: dir)

      expect(output).to include("No issues found")
      expect(status).to be_success
    end
  end

  it "stops without a backtrace when it is interrupted while the code is being loaded", skip: Gem.win_platform? do
    with_project("interrupt.rb" => <<~RUBY) do |dir|
      TracePoint.new(:class) { |point| Process.kill("INT", Process.pid) && sleep(5) if point.path.end_with?("gemxray/cache.rb") }.enable
    RUBY
      output, status = Open3.capture2e(RbConfig.ruby, "-r", File.join(dir, "interrupt.rb"), File.join(GemXray.root, "exe/gemxray"), "version")
      expect([output, status.exitstatus]).to eq(["", 130])
    end
  end
end
