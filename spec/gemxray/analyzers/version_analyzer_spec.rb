# frozen_string_literal: true

RSpec.describe GemXray::Analyzers::VersionAnalyzer do
  def build_gem_entry(name:, version: nil, groups: [])
    GemXray::GemEntry.new(
      name: name,
      version: version,
      groups: groups,
      line_number: 1
    )
  end

  def build_analyzer(config:, gemfile_parser:, stdgems_client:, rails_knowledge:)
    described_class.new(
      config: config,
      gemfile_parser: gemfile_parser,
      stdgems_client: stdgems_client,
      rails_knowledge: rails_knowledge
    )
  end

  def stub_parser(ruby_version: "3.2.2", rails_version: "7.1.3")
    parser = instance_double(GemXray::GemfileParser)
    allow(parser).to receive(:ruby_version).and_return(ruby_version)
    allow(parser).to receive(:rails_version).and_return(rails_version)
    allow(parser).to receive(:sets_source?).and_return(false)
    parser
  end

  def stub_stdgems(default_gems: [])
    instance_double(GemXray::StdgemsClient, lasting_default_gems_for: default_gems)
  end

  describe "#analyze" do
    it "reports unpinned default gems as version_redundant" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir)
        parser = stub_parser
        stdgems = stub_stdgems(default_gems: %w[json csv])
        knowledge = GemXray::RailsKnowledge.new

        analyzer = build_analyzer(
          config: config,
          gemfile_parser: parser,
          stdgems_client: stdgems,
          rails_knowledge: knowledge
        )

        gems = [build_gem_entry(name: "json")]
        results = analyzer.analyze(gems)

        expect(results.length).to eq(1)
        expect(results.first.reasons.first.type).to eq(:version_redundant)
        expect(results.first.reasons.first.detail).to include("already includes this")
      end
    end

    it "does not report default gems from another source" do
      with_project("Gemfile" => %(gem "json", github: "ruby/json"\ngem "timeout"\n)) do |dir|
        results = GemXray::Scanner.new(build_config(dir, only: ["version"], ruby_version: "3.4")).run.results

        expect(results.map(&:gem_name)).to eq(["timeout"])
      end
    end

    it "does not report gems for other implementations of Ruby" do
      gemfile = <<~RUBY
        platforms(:jruby, :rbx) { gem "psych" }
        gem "json", platform: :jruby
        gem "timeout", platforms: [:mri, :jruby]
        gem "stringio", platforms: :windows
      RUBY
      with_project("Gemfile" => gemfile) do |dir|
        results = GemXray::Scanner.new(build_config(dir, only: ["version"], ruby_version: "3.4")).run.results

        expect(results.map(&:gem_name)).to eq(%w[stringio timeout])
      end
    end

    it "checks against another version of Rails before an upgrade" do
      with_project("Gemfile" => %(gem "rails", "7.0.8"\ngem "activerecord-cte"\n)) do |dir|
        report = ->(**options) { GemXray::Scanner.new(build_config(dir, only: ["version"], ruby_version: "3.4", **options)).run }

        expect(report.call.results).to be_empty
        expect(report.call(rails_version: "8.0")).to have_attributes(rails_version: "8.0", results: [have_attributes(gem_name: "activerecord-cte")])
      end
    end

    it "considers the overrides of Bundler for the version of Ruby" do
      skip "Bundler #{Bundler::VERSION} has no overrides" unless Bundler::Dsl.method_defined?(:override)

      allow(GemXray::HttpClient).to receive(:new).and_return(http = FakeHttp.new("https://index.rubygems.org/info/tables" => "1.0.0 |checksum:a,ruby:< 4&>= 3.0\n"))
      allow(http).to receive_messages(close: nil, failure_messages: [])
      lockfile = "GEM\n  remote: https://rubygems.org/\n  specs:\n    tables (1.0.0)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  tables\n"
      blocked = lambda do |override, ruby_version: "4.0"|
        with_project("Gemfile" => %(source "https://rubygems.org"\ngem "tables"\n#{override}\n), "Gemfile.lock" => lockfile) do |dir|
          GemXray::Scanner.new(build_config(dir, only: ["version"], ruby_version: ruby_version)).run.results.map(&:gem_name)
        end
      end

      expect(blocked.call("")).to eq(["tables"])
      expect(blocked.call('override "tables", required_ruby_version: :ignore_upper')).to eq([])
      expect(blocked.call('override :all, required_ruby_version: :ignore_upper')).to eq([])
      expect(blocked.call('override "tables", required_ruby_version: nil')).to eq([])
      expect(blocked.call('override "tables", required_ruby_version: "< 4.0"')).to eq(["tables"])
      expect(blocked.call('override "other", required_ruby_version: :ignore_upper')).to eq(["tables"])
      expect(blocked.call('override "tables", required_ruby_version: :ignore_upper', ruby_version: "2.7")).to eq(["tables"])
    end

    it "reports gems that do not allow the version of Rails or Ruby that is asked for" do
      lockfile = <<~LOCK
        GEM
          remote: https://rubygems.org/
          specs:
            admin (1.0.0)
              tables (>= 1)
            rails (7.0.8)
              railties (= 7.0.8)
            railties (7.0.8)
            tables (1.0.0)
              railties (< 8)

        PLATFORMS
          ruby

        DEPENDENCIES
          admin
          rails
      LOCK
      allow(GemXray::HttpClient).to receive(:new).and_return(http = FakeHttp.new("https://index.rubygems.org/info/tables" => <<~INDEX))
        1.0.0 railties:< 8|checksum:a,ruby:< 4&>= 3.0
        1.1.0 railties:>= 7|checksum:b,ruby:< 4&>= 3.0
        2.0.0 railties:>= 7|checksum:c,ruby:>= 3.0
      INDEX
      allow(http).to receive_messages(close: nil, failure_messages: [])
      with_project("Gemfile" => %(gem "rails"\ngem "admin"\n), "Gemfile.lock" => lockfile, ".ruby-version" => "3.3.0") do |dir|
        report = ->(**options) { GemXray::Scanner.new(build_config(dir, only: ["version"], **options)).run }

        expect(report.call.results).to be_empty
        result = report.call(rails_version: "8.0").results.first
        expect(result).to have_attributes(gem_name: "tables", severity: :warning, type_label: "upgrade-blocked", cleanup_candidate?: false)
        expect(result.reasons.map(&:detail)).to eq(["tables 1.0.0 requires railties < 8, which rules out Rails 8.0", "installed through admin -> tables"])
        expect(result.suggestion.sub(/ --gemfile \S+/, "")).to eq("Update tables to 1.1.0, the lowest version that allows Rails 8.0; you can update it before the upgrade: bundle update --conservative tables")
        expect(report.call(rails_version: "8.0", whitelist: ["tables"]).results).to be_empty
        both = report.call(rails_version: "8.0", ruby_version: "4.0").results.first
        expect(both.reasons.map(&:detail)).to include("tables 1.0.0 requires Ruby >= 3.0, < 4, which rules out Ruby 4.0")
        expect(both.suggestion.sub(/ --gemfile \S+/, "")).to eq("Update tables to 2.0.0, the lowest version that allows Ruby 4.0 and Rails 8.0; you can update it before the upgrade: bundle update --conservative tables")
        File.write(File.join(dir, "Gemfile.lock"), lockfile.sub("tables (>= 1)", "tables (~> 1.0.0)"))
        File.write(File.join(dir, "Gemfile"), %(gem "rails"\ngem "admin"\ngem "tables", "< 1.1"\n))
        expect(report.call(rails_version: "8.0").results.first.suggestion).to eq(
          "Update tables to 1.1.0, the lowest version that allows Rails 8.0; you can update it before the upgrade; what requires an older version has to change too: the Gemfile (< 1.1), admin (~> 1.0.0)"
        )

        http.routes["https://index.rubygems.org/info/tables"] = "1.0.0 railties:< 8|checksum:a\n2.0.0 railties:>= 8|checksum:b\n"
        expect(report.call(rails_version: "8.0").results.first.suggestion).to start_with(
          "Update tables to 2.0.0, the lowest version that allows Rails 8.0; update it as part of the upgrade, because it rules out your current Ruby or Rails"
        )

        http.routes["https://index.rubygems.org/info/rails"] = "8.0.0 |checksum:a,ruby:>= 3.4\n"
        rails = report.call(rails_version: "8.0").results.find { |entry| entry.gem_name == "rails" }
        expect(rails).to have_attributes(suggestion: "Update Ruby before Rails", severity: :warning, cleanup_candidate?: false)
        expect(rails.reasons.map(&:detail)).to eq(["Rails 8.0 requires Ruby >= 3.4, which rules out Ruby 3.3.0"])

        File.delete(File.join(dir, "Gemfile.lock"))
        expect(report.call(rails_version: "8.0").warnings).to eq(["there is no lockfile, so gemxray could not check which gems allow Rails 8.0"])
      end
    end

    it "tells what to do if no build for the platforms of the project allows the new Ruby yet" do
      lockfile = lambda do |*versions|
        <<~LOCK
          GEM
            remote: https://rubygems.org/
            specs:
          #{versions.map { |version| "    parser (#{version})" }.join("\n")}

          PLATFORMS
            arm64-darwin
            x86_64-linux

          DEPENDENCIES
            parser
        LOCK
      end
      builds = lambda do |version, limit|
        ["#{version} |checksum:a,ruby:>= 3.0", *%w[arm64-darwin x86_64-linux].map { |platform| "#{version}-#{platform} |checksum:b,ruby:#{limit}>= 3.0" }].join("\n")
      end
      http = FakeHttp.new("https://index.rubygems.org/info/parser" => builds.call("1.0.0", "< 4.1.dev&"))
      allow(GemXray::HttpClient).to receive(:new).and_return(http)
      allow(http).to receive_messages(close: nil, failure_messages: [])
      suggestion = lambda do |*versions|
        with_project("Gemfile" => %(gem "parser"\n), "Gemfile.lock" => lockfile.call(*versions)) do |dir|
          Dir.chdir(dir) { GemXray::Scanner.new(build_config(dir, only: ["version"], ruby_version: "4.1")).run.results.first&.suggestion }
        end
      end
      locked = %w[1.0.0-arm64-darwin 1.0.0-x86_64-linux]

      expect(suggestion.call(*locked)).to eq(
        "No build of parser allows Ruby 4.1 yet, so wait for one, or compile 1.0.0, the newest version, with `bundle lock --add-platform ruby`"
      )
      expect(suggestion.call("1.0.0", *locked)).to be_nil
      http.routes["https://index.rubygems.org/info/parser"] += "\n#{builds.call('1.1.0', '')}"
      expect(suggestion.call(*locked)).to start_with("Update parser to 1.1.0, the lowest version that allows Ruby 4.1")
      http.routes["https://index.rubygems.org/info/parser"] = "#{builds.call('1.0.0', '< 4.1.dev&')}\n1.2.0 |checksum:c,ruby:>= 3.0"
      expect(suggestion.call(*locked)).to start_with("No build of parser allows Ruby 4.1, so compile 1.2.0, the newest version, with")
    end

    it "tells which builds Ruby needs on Windows since 3.1" do
      lockfile = "GEM\n  remote: https://rubygems.org/\n  specs:\n    parser (1.0.0-x64-mingw32)\n\nPLATFORMS\n  x64-mingw32\n\nDEPENDENCIES\n  parser\n"
      allow(GemXray::HttpClient).to receive(:new).and_return(http = FakeHttp.new)
      allow(http).to receive_messages(close: nil, failure_messages: [])
      suggestion = lambda do |version|
        http.routes["https://index.rubygems.org/info/parser"] = "1.0.0-x64-mingw32 |checksum:a,ruby:< 3.1.dev\n#{version}-x64-mingw-ucrt |checksum:b,ruby:>= 3.1\n"
        with_project("Gemfile" => %(gem "parser"\n), "Gemfile.lock" => lockfile, ".ruby-version" => "3.0.0") do |dir|
          Dir.chdir(dir) { GemXray::Scanner.new(build_config(dir, only: ["version"], ruby_version: "3.3")).run.results.first.suggestion }
        end
      end
      command = "Run `bundle lock --add-platform x64-mingw-ucrt`, because Ruby 3.1 and later need other builds on Windows"

      expect(suggestion.call("1.0.0")).to eq(command)
      expect(suggestion.call("1.1.0")).to eq("#{command}, and update parser to 1.1.0")
    end

    it "tells what to do if a newer Ruby is needed, or if the gem is a part of the project" do
      lockfile = <<~LOCK
        PATH
          remote: engine
          specs:
            engine (1.0.0)
              railties (< 8)

        GEM
          remote: https://rubygems.org/
          specs:
            railties (7.0.8)
            tables (1.0.0)
              railties (< 8)

        PLATFORMS
          ruby

        DEPENDENCIES
          engine!
          tables
      LOCK
      index = "1.0.0 railties:< 8|checksum:a,ruby:>= 3.0\n2.0.0 railties:>= 7|checksum:b,ruby:>= 3.4\n"
      allow(GemXray::HttpClient).to receive(:new).and_return(http = FakeHttp.new("https://index.rubygems.org/info/tables" => index))
      allow(http).to receive_messages(close: nil, failure_messages: [])
      with_project("Gemfile" => %(gem "engine", path: "engine"\ngem "tables"\n), "Gemfile.lock" => lockfile, ".ruby-version" => "3.3.0") do |dir|
        results = GemXray::Scanner.new(build_config(dir, only: ["version"], rails_version: "8.0")).run.results
        expect(results.map(&:suggestion)).to contain_exactly(
          "Allow Rails 8.0 in the gemspec of engine, which is in a local directory",
          "tables 2.0.0 allows Rails 8.0, but requires Ruby >= 3.4, so update Ruby first"
        )
      end
    end

    it "suggests to remove a gem that the new Rails makes unnecessary and that has no version for it" do
      lockfile = lambda do |extra|
        <<~LOCK
          GEM
            remote: https://rubygems.org/
            specs:
              activemodel (7.0.8)
              activerecord (7.0.8)
                activemodel (= 7.0.8)
              composite_primary_keys (14.0.10)
                activerecord (~> 7.0.2)
          #{extra}
          PLATFORMS
            ruby

          DEPENDENCIES
            activerecord
            composite_primary_keys

          RUBY VERSION
             ruby 3.1.6
        LOCK
      end
      index = {
        "composite_primary_keys" => "14.0.10 activerecord:~> 7.0.2|checksum:a\n", "rails" => "8.0.0 |checksum:b,ruby:>= 3.2.0\n"
      }.transform_keys { |name| "https://index.rubygems.org/info/#{name}" }
      allow(GemXray::HttpClient).to receive(:new).and_return(http = FakeHttp.new(index))
      allow(http).to receive_messages(close: nil, failure_messages: [])
      found = lambda do |extra|
        with_project("Gemfile" => %(gem "activerecord"\ngem "composite_primary_keys"\n), "Gemfile.lock" => lockfile.call(extra)) do |dir|
          GemXray::Scanner.new(build_config(dir, only: ["version"], rails_version: "8.0")).run.results.to_h { |result| [result.gem_name, result.suggestion] }
        end
      end

      expect(found.call("")).to eq(
        "activerecord" => "Update Ruby before Rails",
        "composite_primary_keys" => "No newer version of composite_primary_keys allows Rails 8.0, so remove it as part of the upgrade"
      )
      expect(found.call("    keys (1.0.0)\n      composite_primary_keys\n")["composite_primary_keys"]).to include("ask its maintainers")
    end

    it "names what the suggested version needs if the Gemfile rules it out" do
      lockfile = <<~LOCK
        GEM
          remote: https://rubygems.org/
          specs:
            activerecord (7.0.8)
            admin (1.0.0)
              activerecord (< 8)
              search (>= 1)
            search (2.6.0)
              activerecord (>= 6)

        PLATFORMS
          ruby

        DEPENDENCIES
          activerecord
          admin
          search
      LOCK
      index = {
        "admin" => "1.0.0 activerecord:< 8,search:>= 1|checksum:a\n2.0.0 activerecord:>= 7,search:>= 4.0|checksum:b\n",
        "search" => "2.6.0 activerecord:>= 6|checksum:c\n4.0.0 activerecord:>= 6|checksum:d\n"
      }.transform_keys { |name| "https://index.rubygems.org/info/#{name}" }
      allow(GemXray::HttpClient).to receive(:new).and_return(http = FakeHttp.new(index))
      allow(http).to receive_messages(close: nil, failure_messages: [])
      suggestion = lambda do |search|
        with_project("Gemfile" => %(gem "activerecord"\ngem "admin"\n#{search}\n), "Gemfile.lock" => lockfile) do |dir|
          GemXray::Scanner.new(build_config(dir, only: ["version"], rails_version: "8.0")).run.results.first.suggestion
        end
      end

      expect(suggestion.call(%(gem "search", "~> 2.6"))).to eq(
        "Update admin to 2.0.0, the lowest version that allows Rails 8.0; you can update it before the upgrade; it also needs search >= 4.0, but the Gemfile requires ~> 2.6"
      )
      expect(suggestion.call(%(gem "search"))).to match(/before the upgrade: bundle update .*--conservative admin\z/)
    end

    it "follows what the new Rails needs down to the entry of the Gemfile that rules it out" do
      lockfile = <<~LOCK
        GEM
          remote: https://rubygems.org/
          specs:
            actionpack (7.0.8)
              sanitizer (~> 1.0)
            parser (1.13.0)
            rails (7.0.8)
              actionpack (= 7.0.8)
            sanitizer (1.5.0)
              parser (>= 1)

        PLATFORMS
          ruby

        DEPENDENCIES
          parser
          rails
      LOCK
      index = {
        "rails" => "8.0.0 actionpack:= 8.0.0|checksum:a\n",
        "actionpack" => "8.0.0 sanitizer:~> 1.6|checksum:b\n",
        "sanitizer" => "1.5.0 parser:>= 1|checksum:c\n1.6.0 parser:~> 1.14|checksum:d\n1.7.0 parser:>= 1.15|checksum:e\n",
        "parser" => "1.13.0 |checksum:f\n1.14.0 |checksum:g\n1.15.0 |checksum:h\n"
      }.transform_keys { |name| "https://index.rubygems.org/info/#{name}" }
      allow(GemXray::HttpClient).to receive(:new).and_return(http = FakeHttp.new(index))
      allow(http).to receive_messages(close: nil, failure_messages: [])
      found = lambda do |parser|
        with_project("Gemfile" => %(gem "rails"\ngem "parser", "#{parser}"\n), "Gemfile.lock" => lockfile) do |dir|
          GemXray::Scanner.new(build_config(dir, only: ["version"], rails_version: "8.0")).run.results.map { |result| [result.gem_name, result.reasons.first.detail, result.suggestion] }
        end
      end

      expect(found.call("~> 1.13.0")).to eq(
        [["rails", "Rails 8.0.0 needs sanitizer ~> 1.6, which needs parser >= 1.15, but the Gemfile requires ~> 1.13.0", "Change that limit in the Gemfile as part of the upgrade"]]
      )
      # An older version of the sanitizer is enough for this one.
      expect(found.call("~> 1.13, < 1.15")).to be_empty
      http.routes["https://index.rubygems.org/info/actionpack"] = "8.0.0 parser:< 1.13|checksum:b\n"
      http.routes["https://index.rubygems.org/info/parser"] = "1.12.0 |checksum:i\n1.13.0 |checksum:f\n"
      expect(found.call(">= 1")).to eq(
        [["rails", "Rails 8.0.0 needs parser < 1.13, but 1.13.0 is locked, so limit parser in the Gemfile, too", "Add that limit to the Gemfile as part of the upgrade"]]
      )
    end

    it "takes the Rails that the project keeps into account" do
      lockfile = <<~LOCK
        GEM
          remote: https://rubygems.org/
          specs:
            activerecord (7.0.8)
            tables (1.0.0)
              activerecord (< 8)

        PLATFORMS
          ruby

        DEPENDENCIES
          tables

        RUBY VERSION
           ruby 3.3.0
      LOCK
      index = "1.0.0 activerecord:< 8|checksum:a,ruby:< 3.4\n2.0.0 activerecord:>= 8|checksum:b,ruby:>= 3.0\n"
      allow(GemXray::HttpClient).to receive(:new).and_return(http = FakeHttp.new("https://index.rubygems.org/info/tables" => index))
      allow(http).to receive_messages(close: nil, failure_messages: [])
      with_project("Gemfile" => %(gem "tables"\n), "Gemfile.lock" => lockfile) do |dir|
        suggestion = ->(**options) { GemXray::Scanner.new(build_config(dir, only: ["version"], **options)).run.results.first.suggestion }

        expect(suggestion.call(rails_version: "8.0")).to end_with("; update it as part of the upgrade, because it rules out your current Ruby or Rails")
        expect(suggestion.call(ruby_version: "3.4")).to eq("tables 2.0.0 allows Ruby 3.4, but not your version of Rails, so update Rails as well")
        expect(suggestion.call(ruby_version: "3.4", rails_version: "7.0")).to start_with("No newer version of tables allows Ruby 3.4 and Rails 7.0,")
      end
    end

    it "accepts a pinned version of a gem that Rails depends on" do
      names = lambda do |gemfile|
        with_project("Gemfile" => %(gem "rails", "8.0.0"\n#{gemfile})) do |dir|
          GemXray::Scanner.new(build_config(dir, only: ["version"], ruby_version: "3.4")).run.results.map(&:gem_name)
        end
      end

      expect(names.call(%(gem "zeitwerk", "2.6.18"\ngem "marginalia", "1.11.1"\n))).to eq(["marginalia"])
      expect(names.call(%(gem "zeitwerk"\n))).to eq(["zeitwerk"])
    end

    it "does not report pinned default gems" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir)
        parser = stub_parser
        stdgems = stub_stdgems(default_gems: %w[json])
        knowledge = instance_double(GemXray::RailsKnowledge)
        allow(knowledge).to receive(:find_removal).and_return(nil)

        analyzer = build_analyzer(
          config: config,
          gemfile_parser: parser,
          stdgems_client: stdgems,
          rails_knowledge: knowledge
        )

        gems = [build_gem_entry(name: "json", version: "~> 2.7")]
        results = analyzer.analyze(gems)

        # Should not report default gem finding (pinned version)
        default_results = results.select { |r| r.reasons.any? { |reason| reason.detail.include?("already includes this") } }
        expect(default_results).to be_empty
      end
    end

    it "keeps bundled gems because Bundler only loads them from the Gemfile" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir)
        parser = stub_parser
        stdgems = GemXray::StdgemsClient.new
        knowledge = instance_double(GemXray::RailsKnowledge)
        allow(knowledge).to receive(:find_removal).and_return(nil)

        analyzer = build_analyzer(
          config: config,
          gemfile_parser: parser,
          stdgems_client: stdgems,
          rails_knowledge: knowledge
        )

        gems = [build_gem_entry(name: "minitest")]
        results = analyzer.analyze(gems)

        expect(results).to be_empty
      end
    end

    it "reports gems removed in Rails version" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir)
        parser = stub_parser(rails_version: "7.1.0")
        stdgems = stub_stdgems
        knowledge = GemXray::RailsKnowledge.new

        analyzer = build_analyzer(
          config: config,
          gemfile_parser: parser,
          stdgems_client: stdgems,
          rails_knowledge: knowledge
        )

        gems = [build_gem_entry(name: "zeitwerk")]
        results = analyzer.analyze(gems)

        rails_results = results.select { |r| r.reasons.any? { |reason| reason.detail.include?("Rails") } }
        expect(rails_results.length).to eq(1)
        expect(rails_results.first.reasons.first.detail).to include("since Rails 6.0")
      end
    end

    it "does not report Rails changes for older Rails versions" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir)
        parser = stub_parser(rails_version: "5.2.8")
        stdgems = stub_stdgems
        knowledge = GemXray::RailsKnowledge.new

        analyzer = build_analyzer(
          config: config,
          gemfile_parser: parser,
          stdgems_client: stdgems,
          rails_knowledge: knowledge
        )

        gems = [build_gem_entry(name: "zeitwerk")]
        results = analyzer.analyze(gems)

        expect(results).to be_empty
      end
    end

    it "skips whitelisted gems" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir, whitelist: ["json"])
        parser = stub_parser
        stdgems = stub_stdgems(default_gems: %w[json])
        knowledge = instance_double(GemXray::RailsKnowledge)

        analyzer = build_analyzer(
          config: config,
          gemfile_parser: parser,
          stdgems_client: stdgems,
          rails_knowledge: knowledge
        )

        gems = [build_gem_entry(name: "json")]
        results = analyzer.analyze(gems)

        expect(results).to be_empty
      end
    end

    it "sets warning severity for all findings" do
      with_project("Gemfile" => 'source "https://rubygems.org"') do |dir|
        config = build_config(dir)
        parser = stub_parser
        stdgems = stub_stdgems(default_gems: %w[json])
        knowledge = GemXray::RailsKnowledge.new

        analyzer = build_analyzer(
          config: config,
          gemfile_parser: parser,
          stdgems_client: stdgems,
          rails_knowledge: knowledge
        )

        gems = [build_gem_entry(name: "json")]
        results = analyzer.analyze(gems)

        expect(results.first.severity).to eq(:warning)
      end
    end
  end
end
