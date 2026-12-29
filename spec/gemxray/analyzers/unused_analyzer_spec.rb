# frozen_string_literal: true

RSpec.describe GemXray::Analyzers::UnusedAnalyzer do
  def build_gem_entry(name:, groups: [], version: nil, autorequire: nil)
    GemXray::GemEntry.new(
      name: name,
      version: version,
      groups: groups,
      line_number: 1,
      autorequire: autorequire
    )
  end

  def build_snapshot(requires: Set.new, constants: Set.new, dependency_names: Set.new, mentions: Set.new, files: ["app.rb"])
    GemXray::CodeScanner::Snapshot.new(
      requires: requires,
      constants: constants,
      dependency_names: dependency_names,
      mentions: mentions,
      files: files
    )
  end

  def build_analyzer(config:, snapshot:, locked_versions: { "rake" => "13.0.0" }, parse: [], **collaborators)
    parser = instance_double(GemXray::GemfileParser, resolved_version: nil, locked_versions: locked_versions, ruby_version: "3.4.0", local?: false,
                                                            evaluated?: true, parse: parse, runtime_dependencies: [])
    allow(parser).to receive(:sets_source?) { |entry| entry.options.key?(:github) }
    described_class.new(
      config: config,
      gemfile_parser: parser,
      code_snapshot: snapshot,
      gem_metadata_resolver: GemXray::GemMetadataResolver.new,
      **collaborators
    )
  end

  describe "#analyze" do
    it "leaves out gems that Ruby used to have and another gem always loads without declaring them" do
      found = lambda do |tokens, dependency = nil|
        stub_installed_gems("tokens" => { "tokens.rb" => "module Tokens\nend\n#{tokens}" }, "base64" => { "base64.rb" => "module Base64\nend\n" })
        lock = "GEM\n  remote: https://rubygems.org/\n  specs:\n    base64 (1.0.0)\n    tokens (1.0.0)\n#{dependency}\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  base64\n  tokens\n"
        with_project("Gemfile" => %(gem "tokens"\ngem "base64"\n), "Gemfile.lock" => lock, "app.rb" => "Tokens.new\n") do |dir|
          results = GemXray::Scanner.new(build_config(dir, only: ["unused"])).run.results
          out = StringIO.new
          Dir.chdir(dir) { GemXray::CLI.start(%w[why base64], out: out, err: StringIO.new) }
          [results.map(&:gem_name), out.string.lines[1].chomp]
        end
      end

      expect(found.call(%(require "base64"\n))).to eq([[], "Not reported as unused, because tokens does not load without it, but does not declare the dependency."])
      expect(found.call(%(def self.encode\n  require "base64"\nend\n))).to match([["base64"], start_with("Unused: ")])
      expect(found.call(%(require "base64"\n), "      base64\n")).to match([["base64"], start_with("Unused: ")])
    end

    it "leaves out gems that work without a trace in the code" do
      names = %w[bootsnap paint tzinfo-data]
      lock = "GEM\n  remote: https://rubygems.org/\n  specs:\n#{names.map { |name| "    #{name} (1.0.0)\n" }.join}\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n#{names.map { |name| "  #{name}\n" }.join}"
      stub_installed_gems(names.to_h { |name| [name, { "#{name}.rb" => "module #{name.delete('-').capitalize}\nend\n" }] })

      with_project("Gemfile" => names.map { |name| %(gem "#{name}"\n) }.join, "Gemfile.lock" => lock, "app.rb" => "puts 1\n") do |dir|
        expect(GemXray::Scanner.new(build_config(dir, only: ["unused"])).run.results.map(&:gem_name)).to eq(["paint"])
      end
    end

    describe "gems that only development needs" do
      def scan(gemfile, **files)
        names = %w[fetch fetch-paint paint wire]
        lock = "GEM\n  remote: https://rubygems.org/\n  specs:\n    fetch (1.0.0)\n      wire\n    fetch-paint (1.0.0)\n    paint (1.0.0)\n    wire (1.0.0)\n\n" \
               "PLATFORMS\n  ruby\n\nDEPENDENCIES\n#{names.select { |name| gemfile.include?(%("#{name}")) }.map { |name| "  #{name}\n" }.join}"
        stub_installed_gems(names.to_h { |name| [name, { "#{name}.rb" => "module #{name.delete('-').capitalize}\nend\n" }] })
        files = { "Gemfile" => gemfile, "Gemfile.lock" => lock, "config.ru" => "run App\n" }.merge(files.transform_keys(&:to_s)).compact
        with_project(files) { |dir| GemXray::Scanner.new(build_config(dir, only: ["unused"])).run.results }
      end

      it "suggests the group test, and leaves the entry to people" do
        results = scan(%(gem "fetch"\ngem "paint"\n), "lib/app.rb": "Fetch.get\n", "spec/app_spec.rb": "Fetch.get(Paint)\n")

        expect(results.map(&:gem_name)).to eq(["paint"])
        expect(results.first).to have_attributes(severity: :info, type_label: "development-only", gemfile_line: 2, cleanup_candidate?: false,
                                                 suggestion: "Consider moving this entry to the group test")
        expect(results.first.reasons.map(&:detail)).to eq(["only the tests use it, but production installs it as well"])
      end

      it "passes over gems that production does not install or needs anyway" do
        test = { "lib/app.rb": "Fetch.get\n", "spec/app_spec.rb": "Paint.new(Wire)\n" }

        expect(scan(%(gem "fetch"\ngem "wire"\ngem "paint", group: :test\n), **test)).to be_empty
        expect(scan(%(gem "fetch"\ngem "paint", group: :ci\n), **test)).to be_empty
        expect(scan(%(gem "fetch"\ngem "paint", groups: %i[production test]\n), **test).map(&:gem_name)).to eq(["paint"])
        expect(scan(%(gem "fetch"\ngem "paint" # gemxray:ignore unused\n), **test)).to be_empty
      end

      it "reports tools for development, even if only their binstub or settings mention them" do
        tools = %(gem "brakeman"\ngem "rake"\ngem "pry-rails"\ngem "reek", group: :development\n)
        results = scan(tools, "bin/brakeman": %(#!/usr/bin/env ruby\nload Gem.bin_path("brakeman", "brakeman")\n))

        expect(results.map { |result| [result.gem_name, result.severity, result.suggestion] }).to eq(
          [["brakeman", :info, "Consider moving this entry to the groups development and test"]]
        )
        expect(results.first.reasons.map(&:detail)).to eq(["it is a tool for development, but production installs it as well"])
        expect(scan(tools, Rakefile: %(require "brakeman"\n))).to be_empty
        expect(scan(tools, "lib/tasks/check.rake": "task(:check) { Brakeman.run }\n")).to be_empty
        expect(scan(tools, ".gemxray.yml": "whitelist: [brakeman]\n")).to be_empty
      end

      it "takes a directory of the application such as app/features for what it is" do
        expect(scan(%(gem "paint"\n), "app/features/colors.rb": "Paint.new\n")).to be_empty
        expect(scan(%(gem "paint"\n), "config.ru": nil, "app/a.rb": "A = 1\n", "test/a_test.rb": "Paint.new\n").map(&:gem_name)).to eq(["paint"])
      end

      it "does not take shared code outside of the project for tests because of where it is" do
        Dir.mktmpdir do |dir|
          FileUtils.mkdir_p("#{dir}/test/shared")
          File.write("#{dir}/test/shared/colors.rb", "Paint.new\n")

          expect(scan(%(gem "paint"\n), ".gemxray.yml": "scan_dirs: ['#{dir}/test/shared']\n")).to be_empty
        end
      end

      it "shows what speaks against it" do
        result = scan(%(gem "fetch"\ngem "fetch-paint"\n), "lib/app.rb": "Fetch.get\n", "spec/app_spec.rb": %(require "fetch-paint"\n)).first

        expect(result.gem_name).to eq("fetch-paint")
        expect(result.reasons.first.detail).to eq(
          "only the tests use it, but production installs it as well; verify manually because it looks like a plugin of fetch"
        )
      end

      it "says nothing about projects that are not deployed" do
        expect(scan(%(gem "paint"\n), "config.ru": nil, "spec/app_spec.rb": "Paint.new\n")).to be_empty
        expect(scan(%(gem "paint"\n), "engine.gemspec": "", "spec/app_spec.rb": "Paint.new\n")).to be_empty
      end
    end

    describe "dependencies of a gemspec" do
      def scan(dependencies, code, **files)
        specs = "    fetch (1.0.0)\n      wire\n    paint (1.0.0)\n    wire (1.0.0)\n"
        lock = "PATH\n  remote: .\n  specs:\n    tidy (1.0.0)\n#{dependencies.map { |name| "      #{name}\n" }.join}\n" \
               "GEM\n  remote: https://rubygems.org/\n  specs:\n#{specs}\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  tidy!\n"
        gemspec = %(Gem::Specification.new do |spec|\n  spec.name = "tidy"\n  spec.version = "1.0.0"\n) +
                  dependencies.map { |name| %(  spec.add_dependency "#{name}"\n) }.join + "end\n"
        stub_installed_gems({ "fetch" => { "fetch.rb" => "module Fetch\nend\n" }, "paint" => { "paint.rb" => "module Paint\nend\n" }, "wire" => { "wire.rb" => "module Wire\nend\n" } })
        files = { "Gemfile" => "gemspec\n", "Gemfile.lock" => lock, "tidy.gemspec" => gemspec, "lib/tidy.rb" => code }.merge(files.transform_keys(&:to_s))
        with_project(files) { |dir| GemXray::Scanner.new(build_config(dir, only: ["unused"])).run.results }
      end

      it "reports those that the code does not use, but leaves them to people" do
        result, *others = scan(%w[fetch paint], "module Tidy\n  def self.get = Fetch.get\nend\n")

        expect(others).to be_empty
        expect(result).to have_attributes(gem_name: "paint", severity: :warning, type_label: "unused-dependency", gemfile_line: 5, cleanup_candidate?: false,
                                          suggestion: "Consider removing the dependency from tidy.gemspec, so that those who install your gem do not get it")
        expect(result.reasons.first.detail).to eq("tidy.gemspec declares it, but no require or constant reference was found in the scanned code")
        expect(scan(%w[fetch paint], "def tidy = Fetch.get(Paint)\n")).to be_empty
      end

      it "knows the methods of the dependencies" do
        expect(scan(%w[globalize], "def tidy = translates(:title)\n")).to be_empty
        expect(scan(%w[globalize], "def tidy = describes(:title)\n").map(&:gem_name)).to eq(["globalize"])
      end

      it "respects comments in the gemspec" do
        gemspec = %(Gem::Specification.new do |spec|\n  spec.name = "tidy"\n  spec.version = "1.0.0"\n  spec.add_dependency "fetch"\n) +
                  %(  spec.add_dependency "paint" # gemxray:ignore unused -- for the console\nend\n)

        expect(scan(%w[fetch paint], "def tidy = 1\n", "tidy.gemspec": gemspec).map(&:gem_name)).to eq(["fetch"])
      end

      it "suggests a development dependency if only the tests use the gem" do
        result, *others = scan(%w[fetch paint], "def tidy = Fetch.get\n", "spec/tidy_spec.rb": "Paint.new\n")

        expect(others).to be_empty
        expect(result).to have_attributes(gem_name: "paint", severity: :warning, type_label: "unused-dependency", suggestion: start_with("Consider making it a development dependency in tidy.gemspec"))
        expect(result.reasons.first.detail).to eq("tidy.gemspec declares it, but only the tests use it")
      end

      it "passes over gems that are in the Gemfile as well, and has doubts about what Rails loads" do
        expect(scan(%w[fetch paint], "def tidy = Fetch.get\n", Gemfile: %(gemspec\ngem "paint"\n))).to be_empty

        result = scan(%w[fetch propshaft], "def tidy = Fetch.get\n").first
        expect([result.severity, result.reasons.first.detail]).to match([:info, end_with("verify manually because Rails applications may load it on their own")])
      end

      it "passes over limits for other dependencies, and gems that only bundle others" do
        expect(scan(%w[fetch wire], "def tidy = Fetch.get\n")).to be_empty
        expect(scan(%w[fetch paint], "module Tidy\nend\n", "lib/tidy/version.rb": "def version = 1\n")).to be_empty
      end

      it "has doubts if the code uses what only this dependency installs" do
        result = scan(%w[fetch], "def tidy = Wire.open\n").first

        expect([result.severity, result.reasons.first.detail]).to match([:info, end_with("verify manually because your code uses wire, which would no longer be installed")])
      end
    end

    it "inspects the locked version of a gem, even if others are installed" do
      specs = { "1.0.0" => "OldStore", "2.0.0" => "NewStore" }.map do |version, constant|
        directory = Dir.mktmpdir("gems", SPEC_HOME)
        FileUtils.mkdir_p(File.join(directory, "lib"))
        File.write(File.join(directory, "lib", "store.rb"), "module #{constant}\nend\n")
        Gem::Specification.new("store", version).tap { |spec| allow(spec).to receive(:full_gem_path).and_return(directory) }
      end
      allow(Gem::Specification).to receive(:find_all_by_name).and_wrap_original { |original, name| name == "store" ? specs.reverse : original.call(name) }
      lock = "GEM\n  remote: https://rubygems.org/\n  specs:\n    store (1.0.0)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  store\n"
      unused = lambda do |code|
        with_project("Gemfile" => %(gem "store", ">= 1"\n), "Gemfile.lock" => lock, "a.rb" => code) do |dir|
          GemXray::Scanner.new(build_config(dir, only: ["unused"])).run.results.map(&:gem_name)
        end
      end

      expect([unused.call("OldStore.open"), unused.call("NewStore.open")]).to eq([[], ["store"]])
    end

    it "does not report gemxray itself" do
      with_project("Gemfile" => "") do |dir|
        analyzer = build_analyzer(config: build_config(dir), snapshot: build_snapshot)

        expect(analyzer.analyze([build_gem_entry(name: "gemxray", groups: [:development])])).to eq([])
      end
    end

    it "reports gems not found in code as unused" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir)
        snapshot = build_snapshot
        analyzer = build_analyzer(config: config, snapshot: snapshot)

        gems = [build_gem_entry(name: "awesome_print")]
        results = analyzer.analyze(gems)

        expect(results.length).to eq(1)
        expect(results.first.gem_name).to eq("awesome_print")
        expect(results.first.reasons.first.type).to eq(:unused)
      end
    end

    it "is not certain when Bundler cannot evaluate the Gemfile, so that no gem is removed by itself" do
      stub_installed_gems("fancy" => { "fancy.rb" => "module Fancy\nend\n" })
      scan = lambda do |gemfile|
        with_project("Gemfile" => gemfile, "a.rb" => "puts 1\n") { |dir| GemXray::Scanner.new(build_config(dir, only: ["unused"])).run.results.first }
      end

      expect(scan.call(%(gem "fancy"\n))).to have_attributes(severity: :danger, auto_removable?: true)
      [%(gem "fancy"\nraise "x"\n), %(gem "fancy\ngem 'fancy'\n)].each do |gemfile|
        expect(scan.call(gemfile)).to have_attributes(severity: :warning, auto_removable?: false)
        expect(scan.call(gemfile).reasons.first.detail).to end_with("verify manually because the Gemfile could not be evaluated")
      end
    end

    it "is not certain when there is no code next to the Gemfile" do
      stub_installed_gems("fancy" => { "fancy.rb" => "module Fancy\nend\n" })
      files = { "ci/rails.gemfile" => %(gem "fancy"\n), "ci/rails.gemfile.lock" => "GEM\n  specs:\n    fancy (1.0.0)\n", "lib/a.rb" => "Fancy.call\n" }
      scan = lambda do |extra|
        with_project(files.merge(extra)) do |dir|
          GemXray::Scanner.new(build_config(dir, only: ["unused"], gemfile_path: File.join(dir, "ci/rails.gemfile"))).run.results.first
        end
      end

      expect(scan.call({}).reasons.first.detail).to include("no Ruby code in the directory of the Gemfile")
      expect(scan.call({ "ci/.github/scripts/a.rb" => "puts 1\n" }).reasons.first.detail).to include("no Ruby code in the directory of the Gemfile")
      expect(scan.call({}).severity).to eq(:warning)
      expect(scan.call("ci/a.rb" => "").severity).to eq(:danger)
    end

    it "reads the project above a directory with the Gemfiles of Appraisal" do
      stub_installed_gems("fancy" => { "fancy.rb" => "module Fancy\nend\n" })
      lock = "PATH\n  remote: ..\n  specs:\n    tidy (1.0.0)\n      fancy\n\nGEM\n  specs:\n    fancy (1.0.0)\n\nDEPENDENCIES\n  fancy\n  tidy!\n"
      files = { "gemfiles/rails.gemfile" => %(gemspec path: ".."\ngem "fancy"\n), "gemfiles/rails.gemfile.lock" => lock, "lib/tidy.rb" => %(require "fancy"\n),
                "tidy.gemspec" => %(Gem::Specification.new { |spec| spec.name = "tidy"; spec.version = "1.0.0"; spec.add_dependency "fancy" }\n) }
      with_project(files) do |dir|
        config = build_config(dir, only: %w[unused redundant], gemfile_path: File.join(dir, "gemfiles/rails.gemfile"))
        result, *others = GemXray::Scanner.new(config).run.results

        expect(others).to be_empty
        expect(result.reasons.map(&:detail)).to eq(["the gemspec of tidy already declares it"])
        expect(config.in_directory("/copy")).to have_attributes(gemfile_path: "/copy/gemfiles/rails.gemfile", project_root: "/copy")
      end
    end

    it "is not certain when the code for a directory with Gemfiles is elsewhere" do
      stub_installed_gems("fancy" => { "fancy.rb" => "module Fancy\nend\n" })
      scan = lambda do |path, files|
        with_project({ path => %(gem "fancy"\n) }.merge(files)) do |dir|
          result = GemXray::Scanner.new(build_config(dir, only: ["unused"], gemfile_path: File.join(dir, path))).run.results.first
          [result.severity, result.reasons.first.detail[/no Ruby code in the directory of the Gemfile/]]
        end
      end
      no_code = [:warning, "no Ruby code in the directory of the Gemfile"]

      expect(scan.call("ci/gemfiles/a.gemfile", "ci/run.rb" => "puts 1\n", "Gemfile" => "", "app/a.rb" => "Fancy.new\n")).to eq(no_code)
      expect(scan.call("gemfiles/a.gemfile", "Gemfile" => %(gem "fancy"\n))).to eq(no_code)
      expect(scan.call("gemfiles/a.gemfile", "gems.rb" => %(gem "fancy"\n))).to eq(no_code)
      expect(scan.call("gemfiles/a.gemfile", "Gemfile" => "", "app/a.rb" => "puts 1\n")).to eq([:danger, nil])
    end

    it "is not certain while the code of a submodule is missing" do
      severity = lambda do |path, files = {}|
        with_project({ "Gemfile" => "", ".gitmodules" => "[submodule \"x\"]\n\tpath = #{path}\n" }.merge(files)) do |dir|
          stub_installed_gems("fancy" => { "fancy.rb" => "module Fancy\nend\n" })
          build_analyzer(config: build_config(dir), snapshot: build_snapshot).analyze([build_gem_entry(name: "fancy")]).first
        end
      end

      expect(severity.call("app/services/ads").severity).to eq(:warning)
      expect(severity.call("app/services/ads").reasons.first.detail).to include("submodule app/services/ads is not checked out")
      expect(severity.call("app/services/ads", "app/services/ads/client.rb" => "").severity).to eq(:danger)
      expect(severity.call("vendor/grammars").severity).to eq(:danger)
    end

    it "is not certain while a part of the code could not be read" do
      finding = lambda do |unreadable: nil, closed: nil, unlisted: nil, link: nil, **options|
        with_project("Gemfile" => "", "lib/a.rb" => "1", "lib/secret.rb" => "1", "lib/deep/b.rb" => "1") do |dir|
          File.symlink(File.join(dir, "nowhere.rb"), File.join(dir, "lib", link)) if link
          allow(File).to receive(:read).and_call_original
          allow(File).to receive(:read).with(File.join(dir, unreadable), any_args).and_raise(Errno::EACCES) if unreadable
          allow(File).to receive(:executable?).and_call_original
          allow(File).to receive(:executable?).with(File.join(dir, closed)).and_return(false) if closed
          allow(Dir).to receive(:children).and_call_original
          allow(Dir).to receive(:children).with(File.join(dir, unlisted)).and_raise(Errno::EACCES) if unlisted
          stub_installed_gems("fancy" => { "fancy.rb" => "module Fancy\nend\n" })
          config = build_config(dir, **options)
          build_analyzer(config: config, snapshot: GemXray::CodeScanner.new(config).scan).analyze([build_gem_entry(name: "fancy")]).first
        end
      end

      expect(finding.call.severity).to eq(:danger)
      expect(finding.call(link: "gone.rb").severity).to eq(:danger) unless Gem.win_platform?
      expect(finding.call(unreadable: "lib/secret.rb").severity).to eq(:warning)
      expect(finding.call(unreadable: "lib/secret.rb").reasons.first.detail).to include("because lib/secret.rb could not be read")
      expect(finding.call(unlisted: "lib/deep").reasons.first.detail).to include("because lib/deep could not be read")
      expect(finding.call(closed: "lib").reasons.first.detail).to include("because lib could not be read")
      expect(finding.call(scan_dirs: ["../shard"]).reasons.first.detail).to match(%r{because \S*shard could not be read})
    end

    it "does not report gems that are required in code" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir)
        snapshot = build_snapshot(requires: Set.new(["awesome_print"]))
        analyzer = build_analyzer(config: config, snapshot: snapshot)

        gems = [build_gem_entry(name: "awesome_print")]
        results = analyzer.analyze(gems)

        expect(results).to be_empty
      end
    end

    it "does not report gems referenced by constant" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir)
        snapshot = build_snapshot(constants: Set.new(["AwesomePrint"]))
        analyzer = build_analyzer(config: config, snapshot: snapshot)

        gems = [build_gem_entry(name: "awesome_print")]
        results = analyzer.analyze(gems)

        expect(results).to be_empty
      end
    end

    it "does not report gems listed as gemspec dependencies" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir)
        snapshot = build_snapshot(dependency_names: Set.new(["some_gem"]))
        analyzer = build_analyzer(config: config, snapshot: snapshot)

        gems = [build_gem_entry(name: "some_gem")]
        results = analyzer.analyze(gems)

        expect(results).to be_empty
      end
    end

    it "skips whitelisted gems" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir, whitelist: ["bootsnap"])
        snapshot = build_snapshot
        analyzer = build_analyzer(config: config, snapshot: snapshot)

        gems = [build_gem_entry(name: "bootsnap")]
        results = analyzer.analyze(gems)

        expect(results).to be_empty
      end
    end

    it "skips known dev tools" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir)
        snapshot = build_snapshot
        analyzer = build_analyzer(config: config, snapshot: snapshot)

        gems = [
          build_gem_entry(name: "rubocop", groups: [:development]),
          build_gem_entry(name: "rspec", groups: [:test]),
          build_gem_entry(name: "rake")
        ]
        results = analyzer.analyze(gems)

        expect(results).to be_empty
      end
    end

    it "reports development group gems with warning severity" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir)
        snapshot = build_snapshot
        analyzer = build_analyzer(config: config, snapshot: snapshot)

        gems = [build_gem_entry(name: "awesome_print", groups: [:development])]
        results = analyzer.analyze(gems)

        expect(results.first.severity).to eq(:warning)
        expect(results.first.reasons.first.detail).to include("group :development")
      end
    end

    it "reports production gems with danger severity" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir)
        snapshot = build_snapshot
        analyzer = build_analyzer(config: config, snapshot: snapshot)

        stub_installed_gems("unused_prod_gem" => { "unused_prod_gem.rb" => "module UnusedProdGem\nend\n" })
        gems = [build_gem_entry(name: "unused_prod_gem")]
        results = analyzer.analyze(gems)

        expect(results.first.severity).to eq(:danger)
        expect(results.first.reasons.first.detail).to include("no require or constant reference")
      end
    end

    it "only warns when the gem cannot be inspected" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        analyzer = build_analyzer(config: build_config(dir), snapshot: build_snapshot)

        result = analyzer.analyze([build_gem_entry(name: "private_gem")]).first

        expect(result.severity).to eq(:warning)
        expect(result.reasons.first.detail).to include("could not be inspected")
      end
    end

    it "recognizes RSpec matchers by their definition in the gem, except for the names that RSpec has as well" do
      code = "module Tags\n  def have_tag(name); end\n  def respond_to(name); end\nend\n" \
             "RSpec::Matchers.define :be_clean do\nend\nmodule Tags\n  alias_method :with_tag, :have_tag\nend\n"
      stub_installed_gems({ "page_check" => { "page_check.rb" => code } })
      with_project("Gemfile" => %(source "https://rubygems.org"\ngem "page_check"\n)) do |dir|
        unused = lambda do |spec|
          File.write(File.join(dir, "page_spec.rb"), spec)
          GemXray::Scanner.new(build_config(dir, only: ["unused"])).run.results.map(&:gem_name)
        end

        expect(unused.call("it { expect(page).to have_tag(:p) }\n")).to be_empty
        expect(unused.call("it { is_expected.not_to be_clean }\n")).to be_empty
        expect(unused.call("it { should with_tag(:p) }\n")).to be_empty
        expect(unused.call("it { expect(page).to respond_to(:p) }\nhave = { have_tag: 1 }\n")).to eq(["page_check"])
      end
    end

    it "doubts gems when the code uses a dependency that only unused gems install" do
      stub_installed_gems(
        "api_one" => { "api_one.rb" => "module ApiOne\nend\n" }, "api_two" => { "api_two.rb" => "module ApiTwo\nend\n" },
        "http_kit" => { "http_kit.rb" => "module HttpKit\nend\n" }, "server" => { "server.rb" => "module Server\nend\n" }
      )
      lock = lambda do |server_dependency|
        <<~LOCK
          GEM
            remote: https://rubygems.org/
            specs:
              api_one (1.0.0)
                middle
              api_two (1.0.0)
                http_kit
              http_kit (1.0.0)
              json (2.9.1)
              middle (1.0.0)
                http_kit
                json
              server (1.0.0)
          #{server_dependency}
          PLATFORMS
            ruby

          DEPENDENCIES
            api_one
            api_two
            server
        LOCK
      end
      scan = lambda do |code, server_dependency = ""|
        files = { "Gemfile" => %w[api_one api_two server].map { |name| %(gem "#{name}"\n) }.join, "Gemfile.lock" => lock.call(server_dependency), "app.rb" => code }
        with_project(files) do |dir|
          GemXray::Scanner.new(build_config(dir, only: ["unused"], ruby_version: "3.4.0")).run.results.to_h { |result| [result.gem_name, result] }
        end
      end

      results = scan.call("Server.run\nHttpKit.get\n")
      expect(results.transform_values(&:severity)).to eq("api_one" => :warning, "api_two" => :warning)
      expect(results.values.map { |result| result.reasons.first.detail }).to all(include("your code uses http_kit, which would no longer be installed"))
      expect(scan.call("Server.run\nHttpKit.get\n", "      http_kit\n").values.map(&:severity)).to eq(%i[danger danger])
      expect(scan.call(%(Server.run\nrequire "json"\n)).values.map(&:severity)).to eq(%i[danger danger])
    end

    it "reports gems that only have assets when the project mentions none of them" do
      engine = "module Picker\n  class Engine < ::Rails::Engine\n  end\nend\n"
      stub_installed_gems(
        "picker-rails" => { "picker-rails.rb" => "#{engine}Hanami::Assets.sources << 'assets'\n", "../vendor/assets/javascripts/picker/_core.min.js" => "", "../vendor/assets/images/dots.png" => "" },
        "helper-rails" => { "helper-rails.rb" => engine, "../app/assets/javascripts/helper.js" => "", "../app/helpers/a_helper.rb" => "" },
        "coded-rails" => { "coded-rails.rb" => "#{engine}def self.run; end\n", "../app/assets/javascripts/coded.js" => "" }
      )
      gemfile = %w[picker-rails helper-rails coded-rails].map { |name| %(gem "#{name}"\n) }.join
      unused = lambda do |files|
        with_project({ "Gemfile" => gemfile }.merge(files)) do |dir|
          GemXray::Scanner.new(build_config(dir, only: ["unused"])).run.results
        end
      end

      result, = results = unused.call("app/assets/javascripts/application.js" => "//= require jquery\n//= require ./picker\nlet picker = 1\n", "public/a.js" => "'picker'")
      expect(results.map(&:gem_name)).to eq(["picker-rails"])
      expect(result.severity).to eq(:warning)
      expect(result.reasons.first.detail).to include('none of the assets of the gem, such as "dots"', "another gem may load them")

      [
        ["app/assets/javascripts/application.js", "//= require picker/core\n"], ["app/assets/stylesheets/a.css", " *= require picker/core\n"],
        ["app/assets/stylesheets/a.scss", "@import 'picker/*';\n"], ["app/assets/stylesheets/a.sass", "@import picker/core\n"],
        ["app/views/a.html.erb", "<%= image_tag 'dots.png' %>"], ["config/importmap.rb", %(pin "picker/core.min.js"\n)],
        ["config/initializers/assets.rb", "Rails.application.config.assets.precompile += %w[ a.js picker/core.js ]\n"],
        ["vendor/assets/javascripts/all.js", "//= require picker/core\n"], ["app/assets/stylesheets/b.css", "a { background: url(dots.png) }\n"],
        ["app/views/a.html.erb", "<%= image_tag 'a.png', alt: :b %><%= image_tag :dots %>"], ["app/helpers/a_helper.rb", 'image_tag "picker/#{name}.png"']
      ].each { |path, content| expect(unused.call(path => content)).to be_empty, path }
    end

    it "recognizes declarations that the gem adds to other classes" do
      code = "module ClosureTree\n  def has_closure_tree; end\n  def update_order_value; end\nend\n"
      stub_installed_gems({ "closure_tree" => { "closure_tree.rb" => code } })
      with_project("Gemfile" => %(source "https://rubygems.org"\ngem "closure_tree"\n)) do |dir|
        unused = lambda do |source|
          FileUtils.mkdir_p(File.join(dir, "app"))
          File.write(File.join(dir, "app/item.rb"), source)
          GemXray::Scanner.new(build_config(dir, only: ["unused"])).run.results.map(&:gem_name)
        end

        expect(unused.call("class Item\n  has_closure_tree\nend\n")).to be_empty
        expect(unused.call("class Item\n  # has_closure_tree\n  update_order_value\nend\n")).to eq(["closure_tree"])
      end
    end

    it "inspects the parts of a gem for undeclared requirements, and trusts groups that a tool loads itself" do
      stub_installed_gems(
        { "site" => { "site.rb" => "module Site\nend\n" },
          "site-core" => { "site/core.rb" => %(def toml\n  require "toml-parser"\nend\n) },
          "toml-parser" => { "toml-parser.rb" => "module Toml\nend\n" },
          "toml-theme" => { "toml-theme.rb" => "module TomlTheme\nend\n" } }
      )
      gemfile = %(source "https://rubygems.org"\ngem "site"\ngem "toml-parser", require: false\ngem "toml-theme", group: :jekyll_plugins\n)
      lockfile = "GEM\n  remote: https://rubygems.org/\n  specs:\n    site (1.0.0)\n      site-core\n    site-core (1.0.0)\n    " \
                 "toml-parser (1.0.0)\n    toml-theme (1.0.0)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  site\n  toml-parser\n  toml-theme\n"
      with_project("Gemfile" => gemfile, "Gemfile.lock" => lockfile, "Rakefile" => %(require "site"\n)) do |dir|
        results = GemXray::Scanner.new(build_config(dir, only: ["unused"])).run.results

        expect(results.map { |result| [result.gem_name, result.severity] }).to eq([["toml-parser", :warning]])
        expect(results.first.reasons.first.detail).to include("site-core requires it")
      end
    end

    it "only warns about gems for which another gem looks, unless that just monitors them" do
      findings = lambda do |other, constant = "FanCy::Client"|
        stub_installed_gems(
          { other => { "#{other}.rb" => "def client\n  :fancy if defined?(::#{constant})\nend\n" },
            "fancy" => { "fancy.rb" => "module FanCy\n  class Client\n  end\nend\nmodule Zones\nend\n" } }
        )
        with_project("Gemfile" => "") do |dir|
          analyzer = build_analyzer(config: build_config(dir), snapshot: build_snapshot(requires: Set.new([other])))
          analyzer.analyze([build_gem_entry(name: other), build_gem_entry(name: "fancy")])
        end
      end

      expect(findings.call("search").map { |result| [result.gem_name, result.severity] }).to eq([["fancy", :warning]])
      expect(findings.call("search").first.reasons.first.detail).to include("search uses it when it is installed")
      expect(findings.call("sentry-ruby").map(&:severity)).to eq([:danger])
      expect(findings.call("search", "Zones").map(&:severity)).to eq([:danger])
    end

    it "only warns about gems while others cannot be inspected, because those may require them" do
      stub_installed_gems("fancy" => { "fancy.rb" => "module Fancy\nend\n" })
      findings = lambda do |options|
        with_project("Gemfile" => %(gem "fancy"\ngem "private_app"#{options}\n), "app.rb" => %(require "private_app"\n)) do |dir|
          GemXray::Scanner.new(build_config(dir, only: ["unused"], ruby_version: "3.4.0")).run.results
        end
      end

      result = findings.call("").first
      expect(result).to have_attributes(gem_name: "fancy", severity: :warning)
      expect(result.reasons.first.detail).to include("private_app may need it, but could not be inspected")
      expect(findings.call(', path: "private_app"').map(&:severity)).to eq([:danger])
    end

    it "only warns about gems that another gem requires without declaring them" do
      stub_installed_gems(
        { "settings" => { "settings.rb" => %(def toml\n  require "toml-parser"\nend\n) },
          "toml-parser" => { "toml-parser.rb" => "module Toml\nend\n" } }
      )
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        analyzer = build_analyzer(config: build_config(dir), snapshot: build_snapshot(requires: Set.new(["settings"])))
        gems = [build_gem_entry(name: "settings"), build_gem_entry(name: "toml-parser", autorequire: false)]
        result = analyzer.analyze(gems).first

        expect(result).to have_attributes(gem_name: "toml-parser", severity: :warning)
        expect(result.reasons.first.detail).to include("settings requires it without declaring the dependency")

        snapshot = build_snapshot(dependency_names: Set.new(["settings"]))
        result = build_analyzer(config: build_config(dir), snapshot: snapshot).analyze([build_gem_entry(name: "toml-parser")]).first
        expect(result.reasons.first.detail).to include("settings requires it")
      end
    end

    it "only warns about gems that an installed gem picks up by itself" do
      stub_installed_gems(%w[mini_racer ejs libnotify excon].to_h { |name| [name, { "#{name}.rb" => "module #{name.capitalize}\nend\n" }] })
      with_project("Gemfile" => "") do |dir|
        result = lambda do |locked, name = "mini_racer"|
          parser = instance_double(GemXray::GemfileParser, locked_versions: { "rake" => "13.0.0" }, sets_source?: false, local?: false, runtime_dependencies: [], evaluated?: true)
          allow(parser).to receive(:resolved_version) { |name| Gem::Version.new("1.0.0") if locked.include?(name) }
          described_class.new(config: build_config(dir), gemfile_parser: parser, code_snapshot: build_snapshot,
                              gem_metadata_resolver: GemXray::GemMetadataResolver.new)
                         .analyze([build_gem_entry(name: name)]).first
        end

        expect(result.call(%w[mini_racer]).severity).to eq(:danger)
        expect(result.call(%w[mini_racer execjs])).to have_attributes(severity: :warning)
        expect(result.call(%w[mini_racer execjs]).reasons.first.detail).to include("execjs uses it when it is installed")
        expect(result.call(%w[bluecloth yard], "bluecloth").severity).to eq(:warning)
        expect(result.call(%w[libnotify notiffany], "libnotify").reasons.first.detail).to include("notiffany uses it when it is installed")
        expect(result.call(%w[excon httpi], "excon").severity).to eq(:warning)
        expect(result.call(%w[launchy capybara], "launchy").reasons.first.detail).to include("capybara uses it when it is installed")
        expect(result.call(%w[ejs], "ejs").severity).to eq(:danger)
        expect(result.call(%w[ejs sprockets], "ejs").severity).to eq(:warning)
      end
    end

    it "looks into the components of a gem that only bundles others" do
      stub_installed_gems(
        { "pager" => { "pager.rb" => %(require "pager-core"\n) }, "pager-core" => { "pager-core.rb" => "module Paging\nend\n" } }
      )
      edge = GemXray::GemfileParser::DependencyEdge.new(name: "pager-core")
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        analyze = lambda do |constants|
          build_analyzer(config: build_config(dir), snapshot: build_snapshot(constants: Set.new(constants)),
                         dependency_resolver: GemXray::DependencyResolver.new("pager" => [edge]))
            .analyze([build_gem_entry(name: "pager")])
        end

        expect(analyze.call(["Paging"])).to be_empty
        expect(analyze.call(["Other"]).length).to eq(1)
      end
    end

    it "accepts gems that load a dependency with a railtie, unless the Gemfile has that one as well" do
      stub_installed_gems(
        { "env-loader" => { "env-loader.rb" => %(require "env"\n) }, "env" => { "env.rb" => "class Env < Rails::Railtie\nend\n" },
          "css" => { "css.rb" => %(require "press/rails"\n) }, "press-rails" => { "press/rails.rb" => "class Press < Rails::Railtie\nend\n" } }
      )
      edge = GemXray::GemfileParser::DependencyEdge.new(name: "env")
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        unused = lambda do |*names, locked: { "railties" => "8.0.0" }|
          build_analyzer(config: build_config(dir), snapshot: build_snapshot, locked_versions: locked,
                         dependency_resolver: GemXray::DependencyResolver.new("env-loader" => [edge], "css" => [GemXray::GemfileParser::DependencyEdge.new(name: "press-rails")]))
            .analyze(names.map { |name| build_gem_entry(name: name) }).map(&:gem_name)
        end

        expect(unused.call("env-loader")).to be_empty
        expect(unused.call("css")).to be_empty
        expect(unused.call("env-loader", "env")).to eq(["env-loader"])
        # Without Rails, nothing loads the railtie.
        expect(unused.call("env-loader", "env", locked: { "rack" => "3.0.0" })).to eq(%w[env-loader env])
        expect(unused.call("env", locked: {})).to be_empty
      end
    end

    it "reports gems with a railtie in projects without Rails only if they do nothing on their own" do
      railtie = "class Railtie < Rails::Railtie\nend\n"
      stub_installed_gems(
        { "client" => { "client.rb" => "module Client\n#{railtie}end\n" }, "agent" => { "agent.rb" => "module Agent\n#{railtie}end\nRack::Builder.prepend(Agent)\n" },
          "icons-rails" => { "icons-rails.rb" => "module Icons\n#{railtie}end\n", "../vendor/assets/javascripts/icons.js" => "" } }
      )
      with_project("Gemfile" => "", "assets/app.js" => "//= require icons\n") do |dir|
        gems = %w[client agent icons-rails].map { |name| build_gem_entry(name: name) }
        unused = lambda do |*locked, parse: []|
          build_analyzer(config: build_config(dir), snapshot: build_snapshot, locked_versions: locked.to_h { |name| [name, "1.0.0"] }, parse: parse)
            .analyze(gems).map { |result| [result.gem_name, result.severity] }
        end

        expect(unused.call("rack")).to eq([["client", :danger]])
        expect(unused.call("rack", "railties")).to be_empty
        # Rails is in the Gemfile, but not yet in the lockfile.
        expect(unused.call("rack", parse: [build_gem_entry(name: "rails")])).to be_empty
      end
    end

    it "reports gems that only render files of a type that the project does not have" do
      gems = %w[coffee-rails haml-rails jbuilder sass-rails]
      railtie = "class Railtie < Rails::Railtie\nend\n"
      stub_installed_gems(gems.to_h { |name| [name, { "#{name}.rb" => name == "sass-rails" ? "" : railtie }] })
      unused = lambda do |files|
        with_project({ "Gemfile" => "", "app/a.rb" => "" }.merge(files)) do |dir|
          config = build_config(dir)
          build_analyzer(config: config, snapshot: GemXray::CodeScanner.new(config).scan, locked_versions: { "railties" => "8.0.0" })
            .analyze(gems.map { |name| build_gem_entry(name: name) })
        end
      end
      names = ->(files) { gems - unused.call(files).map(&:gem_name) }

      expect(unused.call({}).find { |result| result.gem_name == "jbuilder" }).to have_attributes(
        severity: :warning, reasons: [have_attributes(detail: "the project has no .jbuilder files, and its code does not mention the gem; verify manually because another gem may have such files")]
      )
      expect(names.call("app/views/show.json.jbuilder" => "json.id 1\n")).to eq(["jbuilder"])
      expect(names.call("app/a.rb" => "Jbuilder.encode { |json| json.id 1 }\n")).to eq(["jbuilder"])
      expect(names.call("app/a.rb" => %(haml_template "%p"\n))).to eq(["haml-rails"])
      expect(names.call("vendor/engines/shop/app/views/a.html.haml" => "%p\n")).to eq(["haml-rails"])
      expect(names.call("app/assets/a.js.coffee.erb" => "a = 1\n")).to eq(["coffee-rails"])
      expect(names.call("vendor/assets/a.scss" => "")).to eq(["sass-rails"])
      expect(names.call("config/environments/production.rb" => "config.assets.css_compressor = :sass\n")).to eq(["sass-rails"])
      expect(names.call("config/environments/production.rb" => "# config.assets.css_compressor = :sass\n")).to be_empty
    end

    it "reports gems that Rails loads, but that do nothing until the application calls them" do
      gems = %w[carrierwave simple_form view_component wicked_pdf translations]
      code = "class Railtie < Rails::Railtie\nend\n"
      stub_installed_gems(gems.to_h { |name| [name, { "#{name}.rb" => name == "simple_form" ? "#{code}def simple_form_for\nend\n" : code }] })
      results = lambda do |code|
        with_project("Gemfile" => "", "app/a.rb" => code) do |dir|
          config = build_config(dir)
          build_analyzer(config: config, snapshot: GemXray::CodeScanner.new(config).scan, locked_versions: { "railties" => "8.0.0" })
            .analyze(gems.map { |name| build_gem_entry(name: name) })
        end
      end
      used = ->(code) { gems - results.call(code).map(&:gem_name) }

      expect(results.call("")).to all(have_attributes(severity: :warning, reasons: [have_attributes(detail: end_with("because a scan can miss calls of its methods"))]))
      # Nobody knows what the last one does on its own.
      expect(used.call("")).to eq(["translations"])
      expect(used.call("mount_uploader :image, ImageUploader\n")).to eq(%w[carrierwave translations])
      expect(used.call("simple_form_for(post) { |form| form.input :title }\n")).to eq(%w[simple_form translations])
      expect(used.call("class Card < ViewComponent::Base\nend\n")).to eq(%w[view_component translations])
      expect(used.call(%(render :pdf => "invoice"\n))).to eq(%w[wicked_pdf translations])
    end

    it "reports such gems even if Rails loads what they install" do
      railtie = "class Railtie < Rails::Railtie\nend\n"
      stub_installed_gems("kaminari" => { "kaminari.rb" => %(require "kaminari/core"\n) }, "kaminari-core" => { "kaminari/core.rb" => "#{railtie}def paginate\nend\n" },
                          "draper" => { "draper.rb" => %(require "request_store"\n) }, "request_store" => { "request_store.rb" => railtie })
      edges = { "kaminari" => "kaminari-core", "draper" => "request_store" }.transform_values { |name| [GemXray::GemfileParser::DependencyEdge.new(name: name)] }
      unused = lambda do |code|
        with_project("Gemfile" => "", "app/a.rb" => code) do |dir|
          config = build_config(dir)
          build_analyzer(config: config, snapshot: GemXray::CodeScanner.new(config).scan, locked_versions: { "railties" => "8.0.0" },
                         dependency_resolver: GemXray::DependencyResolver.new(edges))
            .analyze(%w[kaminari draper].map { |name| build_gem_entry(name: name) }).map(&:gem_name)
        end
      end

      expect(unused.call("")).to eq(%w[kaminari draper])
      expect(unused.call("paginate posts\n")).to eq(["draper"])
      expect(unused.call("decorates_assigned :post\n")).to eq(["kaminari"])
    end

    it "reports gems with assets and a few helpers if nothing mentions either" do
      railtie = "class Railtie < Rails::Railtie\nend\n"
      stub_installed_gems(
        "jquery-rails" => { "jquery-rails.rb" => "#{railtie}module Test\n  def assert_select_jquery\n  end\nend\n", "../vendor/assets/javascripts/jquery.js" => "" },
        "chartkick" => { "chartkick.rb" => "#{railtie}def line_chart\nend\n", "../vendor/assets/javascripts/chartkick.js" => "", "../app/views/a.erb" => "" },
        "themes" => { "themes.rb" => %(require "popper"\n) }, "popper" => { "popper.rb" => railtie, "../assets/javascripts/popper.js" => "" }
      )
      names = %w[jquery-rails chartkick themes]
      tree = { "themes" => [GemXray::GemfileParser::DependencyEdge.new(name: "popper")] }
      used = lambda do |files|
        with_project({ "Gemfile" => "" }.merge(files)) do |dir|
          config = build_config(dir)
          results = build_analyzer(config: config, snapshot: GemXray::CodeScanner.new(config).scan, locked_versions: { "railties" => "8.0.0" },
                                   dependency_resolver: GemXray::DependencyResolver.new(tree)).analyze(names.map { |name| build_gem_entry(name: name) })
          names - results.map(&:gem_name)
        end
      end

      expect(used.call({})).to be_empty
      expect(used.call("app/assets/application.js" => "//= require jquery\n")).to eq(["jquery-rails"])
      expect(used.call("test/a_test.rb" => "assert_select_jquery(:html) { }\n")).to eq(["jquery-rails"])
      expect(used.call("app/views/a.html.erb" => "<%= line_chart data %>\n")).to eq(["chartkick"])
      expect(used.call("config/importmap.rb" => %(pin "chartkick", to: "chartkick.js"\n))).to eq(["chartkick"])
      expect(used.call("app/assets/application.js" => "//= require popper\n")).to eq(["themes"])
    end

    it "only warns about a dependency of another gem if the project tests several versions with Appraisal" do
      stub_installed_gems({ "sorter" => { "sorter.rb" => "module Sorter\nend\n" } })
      tree = { "host" => [GemXray::GemfileParser::DependencyEdge.new(name: "sorter")] }
      severities = [{}, { "Appraisals" => "" }].map do |files|
        with_project({ "Gemfile" => 'source "https://rubygems.org"' }.merge(files)) do |dir|
          build_analyzer(config: build_config(dir), snapshot: build_snapshot(requires: Set.new(["host"])),
                         dependency_resolver: GemXray::DependencyResolver.new(tree))
            .analyze([build_gem_entry(name: "host"), build_gem_entry(name: "sorter")]).map(&:severity)
        end
      end

      expect(severities).to eq([[:danger], [:warning]])
    end

    it "only warns about bundled gems unless another gem installs them" do
      stub_installed_gems({ "ostruct" => { "ostruct.rb" => "class Unrelated\nend\n" } })
      edge = GemXray::GemfileParser::DependencyEdge.new(name: "ostruct")
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        result = lambda do |tree|
          analyzer = build_analyzer(config: build_config(dir), snapshot: build_snapshot(requires: Set.new(["host"])),
                                    stdgems_client: GemXray::StdgemsClient.new,
                                    dependency_resolver: GemXray::DependencyResolver.new(tree))
          analyzer.analyze([build_gem_entry(name: "host"), build_gem_entry(name: "ostruct")]).first
        end

        unneeded = result.call({})
        expect([unneeded.severity, unneeded.reasons.first.detail]).to match([:warning, include("it ships with Ruby")])
        expect(result.call({ "host" => [edge] }).severity).to eq(:danger)
      end
    end

    it "only warns about gems that a dependency of another gem requires" do
      stub_installed_gems("host" => { "host.rb" => "" }, "host_cache" => { "host_cache.rb" => %(require "pool"\n) }, "pool" => { "pool.rb" => "module Pool\nend\n" })
      edge = GemXray::GemfileParser::DependencyEdge.new(name: "host_cache")
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        entries = [build_gem_entry(name: "host"), GemXray::GemEntry.new(name: "pool", line_number: 2)]
        locked_versions = { "host" => "1.0.0", "host_cache" => "1.0.0", "pool" => "1.0.0" }
        result = build_analyzer(config: build_config(dir), snapshot: build_snapshot(requires: Set.new(["host"])),
                                dependency_resolver: GemXray::DependencyResolver.new({ "host" => [edge] }), locked_versions: locked_versions).analyze(entries).first

        expect([result.gem_name, result.severity]).to eq(["pool", :warning])
        expect(result.reasons.first.detail).to include("host_cache requires it")
      end
    end

    it "only warns about entries that adjust the dependency of another gem" do
      stub_installed_gems("host" => { "host.rb" => "" }, "parser-core" => { "parser-core.rb" => "class Unrelated\nend\n" })
      edge = GemXray::GemfileParser::DependencyEdge.new(name: "parser-core")
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        result = lambda do |tree, locked_versions: { "host" => "1.0.0" }, **attributes|
          entries = [build_gem_entry(name: "host"), GemXray::GemEntry.new(name: "parser-core", line_number: 2, **attributes)]
          build_analyzer(config: build_config(dir), snapshot: build_snapshot(requires: Set.new(["host"])),
                         dependency_resolver: GemXray::DependencyResolver.new(tree), locked_versions: locked_versions)
            .analyze(entries).first
        end

        fork = result.call({ "host" => [edge] }, options: { github: "me/parser-core" })
        expect([fork.severity, fork.reasons.first.detail]).to match([:info, include("replaces the source of a dependency of host")])
        pin = result.call({ "host" => [edge] }, version: "< 2")
        expect([pin.severity, pin.reasons.first.detail]).to match([:info, include("limits the version of a dependency of host")])
        build = result.call({ "host" => [edge] }, options: { force_ruby_platform: true })
        expect([build.severity, build.reasons.first.detail]).to match([:info, include("chooses the build of a dependency of host")])
        expect(result.call({}, version: "< 2").severity).to eq(:danger)
        expect(result.call({}, version: "< 2", locked_versions: {}).reasons.first.detail).to include("only a lockfile shows")
        expect(result.call({}, locked_versions: {}).severity).to eq(:danger)
        expect(result.call({ "host" => [edge] }).severity).to eq(:danger)
        # The analyzer for redundant entries only follows two levels.
        expect(result.call({ "host" => [edge] }).reasons.first.detail).to end_with("in the scanned code")
        links = %w[a b].to_h { |name| [name, GemXray::GemfileParser::DependencyEdge.new(name: name)] }
        far = result.call({ "host" => [links["a"]], "a" => [links["b"]], "b" => [edge] })
        expect([far.severity, far.reasons.first.detail]).to match([:danger, end_with("in the scanned code; b installs it, too")])
      end
    end

    it "only warns about plugins of another gem in the Gemfile" do
      stub_installed_gems({ "puma-stats" => { "puma/stats.rb" => "module PumaStats\nend\n" } })
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        analyzer = build_analyzer(config: build_config(dir), snapshot: build_snapshot(requires: Set.new(["puma"])))

        results = analyzer.analyze([build_gem_entry(name: "puma"), build_gem_entry(name: "puma-stats")])

        expect(results.map(&:gem_name)).to eq(["puma-stats"])
        expect(results.first.severity).to eq(:warning)
        expect(results.first.reasons.first.detail).to include("plugin of puma")
      end
    end

    it "finds the commands of a gem that Ruby code runs, but not a gem with the name of another program" do
      stub_installed_gems({ "paint" => { "paint.rb" => "module Paint\nend\n" } }, ["paint-it"])
      found = lambda do |code|
        with_project("Gemfile" => %(gem "paint"\n), "app.rb" => code) do |dir|
          config = build_config(dir)
          build_analyzer(config: config, snapshot: GemXray::CodeScanner.new(config).scan).analyze([GemXray::GemEntry.new(name: "paint")]).empty?
        end
      end
      used = [%(system("paint-it", path)), %(system "paint-it a.png"), %(sh "paint-it a.png"), %(IO.popen(["paint-it", path])), %(Open3.capture2e("paint-it")),
              %(pid = spawn({ "A" => "1" }, "paint-it")), "x = `paint-it a.png`", "x = %x(paint-it a.png)"]

      expect(used.reject(&found)).to be_empty
      expect([%(system("paint a.png")), %(puts "paint-it"), %(# system("paint-it"))].select(&found)).to be_empty
    end

    it "finds usage through the files and executables that the gem ships" do
      stub_installed_gems(
        { "multi-tool" => { "other_name/entry.rb" => "module OtherName\nend\n" } }, ["multi"]
      )
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir)
        used = [
          build_snapshot(requires: Set.new(["other_name/entry"])),
          build_snapshot(constants: Set.new(["OtherName::Thing"])),
          build_snapshot(mentions: Set.new(["multi"]))
        ]

        used.each do |snapshot|
          expect(build_analyzer(config: config, snapshot: snapshot).analyze([build_gem_entry(name: "multi-tool")])).to be_empty
        end
      end
    end

    it "detects gems used via sub-path require" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir)
        snapshot = build_snapshot(requires: Set.new(["my_gem/utils"]))
        analyzer = build_analyzer(config: config, snapshot: snapshot)

        gems = [build_gem_entry(name: "my_gem")]
        results = analyzer.analyze(gems)

        expect(results).to be_empty
      end
    end

    it "finds usage of the library that only this variant of it installs" do
      stub_installed_gems("toolbox" => { "toolbox.rb" => "module Toolbox\nend\n" }, "toolbox_vendored" => { "vendored.rb" => "module Vendored\nend\n" })
      edge = GemXray::GemfileParser::DependencyEdge.new(name: "toolbox", requirement: Gem::Requirement.default)
      with_project("Gemfile" => "") do |dir|
        analyze = lambda do |other_dependencies|
          resolver = GemXray::DependencyResolver.new("toolbox_vendored" => [edge], "devise" => other_dependencies)
          snapshot = build_snapshot(constants: Set.new(["Toolbox"]))
          analyzer = build_analyzer(config: build_config(dir), snapshot: snapshot, dependency_resolver: resolver)
          analyzer.analyze(%w[toolbox_vendored devise].map { |name| build_gem_entry(name: name) }).map(&:gem_name)
        end

        expect(analyze.call([])).to be_empty
        expect(analyze.call([edge])).to eq(["toolbox_vendored"])
      end
    end

    it "finds validators that a model names by their option" do
      model = <<~RUBY
        class User < ApplicationRecord
          validates :contact, email: { mode: :strict }
          validates :backup, 'mail_check/address': true
          validates :homepage,
                    presence: true,
                    :web_url => true
          scope :recent, -> { order(phone: :desc) }
        end
      RUBY
      with_project("Gemfile" => "", "app/models/user.rb" => model) do |dir|
        stub_installed_gems(
          "gem_a" => { "gem_a.rb" => "class EmailValidator < ActiveModel::EachValidator\nend\n" },
          "gem_b" => { "gem_b.rb" => "module ActiveModel\n  module Validations\n    class WebUrlValidator < EachValidator\n    end\n  end\nend\n" },
          "gem_c" => { "gem_c.rb" => "module ActiveModel\n  module Validations\n    class PhoneValidator < EachValidator\n    end\n  end\nend\n" },
          "gem_d" => { "gem_d.rb" => "module MailCheck\n  class AddressValidator < ActiveModel::EachValidator\n  end\nend\n" }
        )
        config = build_config(dir)
        analyzer = build_analyzer(config: config, snapshot: GemXray::CodeScanner.new(config).scan)

        results = analyzer.analyze(%w[gem_a gem_b gem_c gem_d].map { |name| build_gem_entry(name: name) })

        expect(results.map(&:gem_name)).to eq(["gem_c"])
      end
    end

    it "skips autoloaded gems" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir)
        snapshot = build_snapshot
        analyzer = build_analyzer(config: config, snapshot: snapshot)

        gems = [build_gem_entry(name: "devise")]
        results = analyzer.analyze(gems)

        expect(results).to be_empty
      end
    end

    it "skips gems with ignored override" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir, overrides: { puma: { severity: "ignore" } })
        snapshot = build_snapshot
        analyzer = build_analyzer(config: config, snapshot: snapshot)

        gems = [build_gem_entry(name: "puma")]
        results = analyzer.analyze(gems)

        expect(results).to be_empty
      end
    end
  end
end
