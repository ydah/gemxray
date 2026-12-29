# frozen_string_literal: true

RSpec.describe GemXray::Analyzers::RedundantAnalyzer do
  it "reports pinned versions as info when the resolved lockfile version is compatible" do
    files = sample_project_files.dup
    files["Gemfile"] = files["Gemfile"].sub('gem "mail"', 'gem "mail", "~> 2.8"')
    files["Gemfile.lock"] = files["Gemfile.lock"].sub("  mail\n", "  mail (~> 2.8)\n")

    with_project(files) do |project_dir|
      parser = GemXray::GemfileParser.new(File.join(project_dir, "Gemfile"))
      gems = parser.parse
      config = build_config(project_dir)
      resolver = GemXray::DependencyResolver.new(parser.dependency_tree)
      analyzer = described_class.new(
        config: config,
        gemfile_parser: parser,
        dependency_resolver: resolver
      )

      result = analyzer.analyze(gems).find { |entry| entry.gem_name == "mail" }

      expect(result.severity).to eq(:info)
      expect(result.reasons.map(&:detail).any? { |detail| detail.include?("version is pinned in Gemfile") }).to be(true)
    end
  end

  it "leaves gems alone whose entry decides where they come from" do
    lock = "GEM\n  remote: https://gems.example.com/\n  specs:\n    child (1.0.0)\n    parent (1.0.0)\n      child\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  child\n  parent\n"
    redundant = lambda do |gemfile|
      with_project("Gemfile" => gemfile, "Gemfile.lock" => lock) do |dir|
        parser = GemXray::GemfileParser.new(File.join(dir, "Gemfile"))
        resolver = GemXray::DependencyResolver.new(parser.dependency_tree)
        described_class.new(config: build_config(dir), gemfile_parser: parser, dependency_resolver: resolver).analyze(parser.parse).map(&:gem_name)
      end
    end

    expect(redundant.call(%(source "https://gems.example.com"\ngem "parent"\ngem "child"\n))).to eq(["child"])
    expect(redundant.call(%(source "https://rubygems.org"\ngem "parent"\nsource("https://gems.example.com") { gem "child" }\n))).to eq([])
  end

  it "needs a parent that is installed wherever the gem is" do
    lockfile = <<~LOCK
      GEM
        remote: https://rubygems.org/
        specs:
          rack (3.1.8)
          rackup (2.2.1)
            rack (>= 3)

      DEPENDENCIES
        rack
        rackup
    LOCK
    redundant = lambda do |gem, parent|
      with_project("Gemfile" => %(gem "rack"#{gem}\ngem "rackup"#{parent}\n), "Gemfile.lock" => lockfile) do |project_dir|
        parser = GemXray::GemfileParser.new(File.join(project_dir, "Gemfile"))
        described_class.new(
          config: build_config(project_dir), gemfile_parser: parser, dependency_resolver: GemXray::DependencyResolver.new(parser.dependency_tree)
        ).analyze(parser.parse).map(&:gem_name)
      end
    end

    expect(redundant.call("", "")).to eq(["rack"])
    # Without evaluating the Gemfile, too.
    broken = ->(before, after = "end") { redundant.call("\n#{before}", "\n#{after}\nraise 'broken'") }
    expect(broken.call("begin")).to eq(["rack"])
    expect(broken.call("if true then 1 end\ndef x = 1\nbegin")).to eq(["rack"])
    expect(broken.call("platforms :jruby do # comment")).to be_empty
    expect(broken.call("install_if -> { false } do")).to be_empty
    expect(broken.call("if ENV['NOPE']")).to be_empty
    expect(broken.call("group :test, optional: true do\nif true\n1\nend")).to be_empty
    expect(redundant.call("", ", platforms: :jruby")).to be_empty
    expect(redundant.call("", ", install_if: false")).to be_empty
    everywhere = ", platforms: [:ruby, :windows]"
    expect(redundant.call(everywhere, everywhere)).to eq(["rack"])
    expect(redundant.call(everywhere, "#{everywhere}, install_if: false")).to be_empty
    expect(redundant.call(", platforms: :jruby", "")).to eq(["rack"])
    expect(redundant.call(", platforms: :jruby", ", platforms: [:jruby, :windows]")).to eq(["rack"])
    expect(redundant.call(", platforms: [:jruby, :windows]", ", platforms: :jruby")).to be_empty
  end

  it "skips redundant findings when the pinned version is incompatible with the parent dependency" do
    with_project(incompatible_redundant_project_files) do |project_dir|
      parser = GemXray::GemfileParser.new(File.join(project_dir, "Gemfile"))
      config = build_config(project_dir, only: ["redundant"])
      analyzer = described_class.new(
        config: config,
        gemfile_parser: parser,
        dependency_resolver: GemXray::DependencyResolver.new(parser.dependency_tree)
      )

      result = analyzer.analyze(parser.parse).find { |entry| entry.gem_name == "mail" }

      expect(result).to be_nil
    end
  end

  it "only counts parents that are installed whenever the gem is" do
    lock = <<~LOCK
      GEM
        remote: https://rubygems.org/
        specs:
          rack (3.0.0)
          rack-test (2.1.0)
            rack (>= 1.3)

      PLATFORMS
        ruby

      DEPENDENCIES
        rack
        rack-test
    LOCK
    redundant_names = lambda do |gemfile|
      with_project("Gemfile" => gemfile, "Gemfile.lock" => lock) do |dir|
        GemXray::Scanner.new(build_config(dir, only: ["redundant"])).run.results.map(&:gem_name)
      end
    end

    expect(redundant_names.call(%(gem "rack"\ngem "rack-test", group: :test\n))).to eq([])
    expect(redundant_names.call(%(gem "rack", group: :test\ngem "rack-test", group: :test\n))).to eq(["rack"])
    expect(redundant_names.call(%(gem "rack", group: :test\ngem "rack-test"\n))).to eq(["rack"])
  end

  it "takes versions that the Gemfile chooses with code for intentional" do
    lock = <<~LOCK
      GEM
        remote: https://rubygems.org/
        specs:
          json (2.9.0)
          text (1.0.0)
            json

      PLATFORMS
        ruby

      DEPENDENCIES
        json
        text
    LOCK
    severities = lambda do |entry|
      with_project("Gemfile" => "gem \"text\"\n#{entry}\n", "Gemfile.lock" => lock, "app.rb" => %(require "text"\n)) do |project_dir|
        results = GemXray::Scanner.new(build_config(project_dir, only: %w[redundant unused version], ruby_version: "3.4")).run.results
        results.find { |result| result.gem_name == "json" }.reasons.to_h { |reason| [reason.type, reason.severity] }
      end
    end

    [
      %(gem "json", ENV["GEMXRAY_JSON"]), %(gem("json", *ENV["GEMXRAY_JSON"], require: false)), %(version = nil\ngem "json", version),
      %(if ENV["GEMXRAY_JSON"]\n  gem "json", "~> 2.8.0"\nelse\n  gem "json"\nend), %(gem "json", # the newest\n  ENV["GEMXRAY_JSON"]), %q(gem "json", "#{ENV["GEMXRAY_JSON"] || ">= 0"}"),
      %(gem "json", ENV["GEMXRAY_JSON"]\n<<<<<<< HEAD)
    ].each { |entry| expect(severities.call(entry)).to eq({ redundant: :info, unused: :info }), entry }
    [%(gem "json"), %(gem "json", require: false), %(gem "json", :require => false), %(gem "json", platforms: :ruby), %(gem "json", # used by the API\n  require: false)].each do |entry|
      expect(severities.call(entry)).to include(redundant: :warning, version_redundant: :warning), entry
    end
  end

  it "reports entries that the gemspec of the project already declares" do
    stub_installed_gems("table" => { "table.rb" => "module Table\nend\n" })
    lock = <<~LOCK
      PATH
        remote: .
        specs:
          tidy (1.0.0)
            table

      GEM
        remote: https://rubygems.org/
        specs:
          table (1.0.0)
            text
          text (1.0.0)

      PLATFORMS
        ruby

      DEPENDENCIES
        table
        text
        tidy!
    LOCK
    results = lambda do |gemfile, code, others = {}|
      files = { "tidy.gemspec" => %(Gem::Specification.new { |spec| spec.name = "tidy"; spec.version = "1.0.0"; spec.add_dependency "table" }\n),
                "Gemfile" => "gemspec\n#{gemfile}\n", "Gemfile.lock" => lock, "lib/tidy.rb" => code }.merge(others).compact
      with_project(files) do |project_dir|
        GemXray::Scanner.new(build_config(project_dir, only: ["redundant"])).run.results.to_h { |result| [result.gem_name, [result.severity, result.reasons.first.detail]] }
      end
    end
    declared = "the gemspec of tidy already declares it"

    expect(results.call(%(gem "table"), %(require "table"\nTable.new\n))).to eq("table" => [:warning, declared])
    expect(results.call(%(gem "table", "~> 1.0"), %(require "table"\n))).to eq("table" => [:info, declared])
    expect(results.call(%(gem "table"), "Table.new\n")).to eq(
      "table" => [:warning, "#{declared}; your code uses it without a require, so add one if you remove the entry"]
    )
    expect(results.call(%(gem "text"), "")).to eq("text" => [:warning, "already installed as a dependency of tidy (tidy -> table -> text)"])
    expect(results.call(%(gem "text"), %(require "text"\n))["text"].first).to eq(:info)
    expect(results.call("", "")).to be_empty
    expect(results.call(%(gem "table", force_ruby_platform: true), "")).to be_empty
    expect(results.call(%(%w[table].each { |name| gem name, force_ruby_platform: true }), "")).to be_empty
    gemspec = %(Gem::Specification.new { |spec| spec.name = "tidy"; spec.version = "1.0.0"; spec.add_dependency "table" }\n)
    expect(results.call(%(gem "table"), "", "tidy.gemspec" => nil, "other.gemspec" => gemspec)).to eq("table" => [:warning, declared])
    in_directory = { "Gemfile" => %(gemspec path: "core"\ngem "table"\n), "Gemfile.lock" => lock.sub("remote: .", "remote: core"),
                     "tidy.gemspec" => nil, "core/tidy.gemspec" => gemspec }
    expect(results.call("", %(require "table"\n), in_directory)).to eq("table" => [:warning, declared])
    # The Gemfile has no entry for a development dependency.
    development = %(Gem::Specification.new { |spec| spec.name = "tidy"; spec.version = "1.0.0"; spec.add_development_dependency "text" }\n)
    expect(results.call("", "", "tidy.gemspec" => development)).to be_empty
    # The project itself is not a gem.
    component = %(path "." do\n  gem "tidy"\nend\ngem "table"\n)
    elsewhere = { "Gemfile" => component, "tidy.gemspec" => nil, "tidy/tidy.gemspec" => gemspec }
    expect(results.call("", %(require "table"\n), elsewhere)).to eq("table" => [:info, "already installed as a dependency of tidy"])
  end

  it "keeps entries that decide where the gem comes from" do
    lock = <<~LOCK
      GIT
        remote: https://github.com/me/rack.git
        revision: 0123456789abcdef0123456789abcdef01234567
        specs:
          rack (3.0.0)

      GEM
        remote: https://rubygems.org/
        specs:
          rack-test (2.1.0)
            rack (>= 1.3)

      PLATFORMS
        ruby

      DEPENDENCIES
        rack!
        rack-test
    LOCK
    [%(gem "rack", github: "me/rack"\n), %(git "https://github.com/me/rack.git" do\n  gem "rack"\nend\n)].each do |entry|
      with_project("Gemfile" => %(source "https://rubygems.org"\n#{entry}gem "rack-test"\n), "Gemfile.lock" => lock) do |dir|
        expect(GemXray::Scanner.new(build_config(dir, only: ["redundant"])).run.results).to eq([])
      end
    end
  end

  it "reports gems that the code uses directly as info" do
    stub_installed_gems("mail" => { "mail.rb" => "module Mail\nend\n" })
    result = lambda do |code|
      with_project(sample_project_files.merge("app/mailers/user_mailer.rb" => code)) do |dir|
        GemXray::Scanner.new(build_config(dir, only: ["redundant"])).run.results.find { |entry| entry.gem_name == "mail" }
      end
    end

    expect(result.call("# Mail.new\n").severity).to eq(:warning)
    [%(require "mail"\n), "Mail::Message.new\n"].each do |code|
      expect(result.call(code).severity).to eq(:info)
      expect(result.call(code).reasons.last.detail).to eq("your project uses it directly, so this may be intentional")
    end
  end

  it "takes entries that load a certain file for intentional" do
    result = lambda do |options|
      gemfile = sample_project_files.fetch("Gemfile").sub(/^gem "mail".*/, %(gem "mail"#{options}))
      with_project(sample_project_files.merge("Gemfile" => gemfile, "app/mailers/user_mailer.rb" => "")) do |dir|
        GemXray::Scanner.new(build_config(dir, only: ["redundant"])).run.results.find { |entry| entry.gem_name == "mail" }
      end
    end

    ["", ", require: false", %(, require: "mail")].each { |options| expect(result.call(options).severity).to eq(:warning) }
    expect(result.call(%(, require: ["mail", "mail/all"]))).to have_attributes(severity: :info)
    expect(result.call(%(, require: "mail/all")).reasons.last.detail)
      .to eq("Bundler.require loads mail/all because of the entry, so this may be intentional")
  end

  it "treats calls and settings as direct use" do
    severity = lambda do |files|
      with_project(sample_project_files.merge("app/mailers/user_mailer.rb" => "").merge(files)) do |dir|
        results = GemXray::Scanner.new(build_config(dir, only: ["redundant"])).run.results
        results.find { |result| result.gem_name == "mail" }.severity
      end
    end

    expect(severity.call({})).to eq(:warning)
    expect(severity.call("config/application.rb" => "config.mail.delivery = true\n")).to eq(:info)
    expect(severity.call(".mail.yml" => "enabled: true\n")).to eq(:info)
  end

  it "warns when only Bundler.require loads the gem" do
    detail = lambda do |entry, code, parent_code, sibling_code = ""|
      stub_installed_gems({ "actionmailer" => { "action_mailer.rb" => parent_code }, "actionpack" => { "action_pack.rb" => sibling_code } }, [], "7.1.3")
      with_project(sample_project_files.merge("lib/mailer.rb" => code)) do |dir|
        path = File.join(dir, "Gemfile")
        File.write(path, File.read(path).sub('gem "mail"', entry))
        results = GemXray::Scanner.new(build_config(dir, only: ["redundant"])).run.results
        results.find { |result| result.gem_name == "mail" }.reasons.first.detail
      end
    end
    hint = "actionmailer does not seem to load it"

    expect(detail.call('gem "mail"', "Mail::Message.new", "module ActionMailer; end")).to include(hint)
    expect(detail.call('gem "mail"', "Mail::Message.new", %(require "mail"\n))).not_to include(hint)
    expect(detail.call('gem "mail"', "Mail::Message.new", "", %(require "mail"\n))).not_to include(hint)
    expect(detail.call('gem "mail"', %(require "mail"\nMail::Message.new), "")).not_to include(hint)
    expect(detail.call('gem "mail", require: false', "Mail::Message.new", "")).not_to include(hint)
  end

  it "does not ask for a require when another entry loads the gem" do
    stub_installed_gems(
      "doorkeeper-i18n" => { "doorkeeper-i18n.rb" => "module DoorkeeperI18n; end" },
      "doorkeeper-openid_connect" => { "doorkeeper/openid_connect.rb" => %(require "doorkeeper"\n) }
    )
    lock = <<~LOCK
      GEM
        remote: https://rubygems.org/
        specs:
          doorkeeper (1.0.0)
          doorkeeper-i18n (1.0.0)
            doorkeeper (>= 1.0)
          doorkeeper-openid_connect (1.0.0)
            doorkeeper (>= 1.0)

      PLATFORMS
        ruby

      DEPENDENCIES
        doorkeeper
        doorkeeper-i18n
        doorkeeper-openid_connect
    LOCK
    gemfile = %(gem "doorkeeper"\ngem "doorkeeper-i18n"\ngem "doorkeeper-openid_connect"\n)

    with_project("Gemfile" => gemfile, "Gemfile.lock" => lock, "config/oauth.rb" => "Doorkeeper.configure {}\n") do |dir|
      results = GemXray::Scanner.new(build_config(dir, only: ["redundant"])).run.results

      expect(results.map { |result| result.reasons.first.detail }).to eq(["already installed as a dependency of doorkeeper-i18n"])
    end
  end
end
