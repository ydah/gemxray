# frozen_string_literal: true

RSpec.describe GemXray::Analyzers::SecurityAnalyzer do
  def advisory_db_files(gem_name:, cve: "2020-8161", patched_versions: [">= 2.0.9"], unaffected_versions: [], scores: {})
    {
      "advisory-db/gems/#{gem_name}/#{cve}.yml" => <<~YAML
        ---
        gem: #{gem_name}
        cve: #{cve}
        title: Vulnerable #{gem_name}
        url: https://example.test/#{cve}
        patched_versions:
        #{patched_versions.map { |version| "  - \"#{version}\"" }.join("\n")}
        unaffected_versions:
        #{unaffected_versions.map { |version| "  - \"#{version}\"" }.join("\n")}
        #{scores.map { |name, score| "#{name}: #{score}" }.join("\n")}
      YAML
    }
  end

  def build_security_analyzer(project_dir, http: FakeHttp.new, **options)
    parser = GemXray::GemfileParser.new(File.join(project_dir, "Gemfile"))
    config_options = {
      only: ["security"],
      security: {
        enabled: true,
        advisory_db_path: File.join(project_dir, "advisory-db"),
        cache_ttl: 0
      }
    }.merge(options)
    config = build_config(project_dir, **config_options)
    resolver = GemXray::DependencyResolver.new(parser.dependency_tree)
    [described_class.new(config: config, gemfile_parser: parser, dependency_resolver: resolver, http: http), parser]
  end

  describe "release series without security fixes" do
    def scan(files, today: "2026-12-28", ignore: [])
      allow(Date).to receive(:today).and_return(Date.parse(today))
      with_project(files.merge(advisory_db_files(gem_name: "rack"))) do |project_dir|
        security = { enabled: true, advisory_db_path: File.join(project_dir, "advisory-db"), cache_ttl: 0, ignore: ignore }
        analyzer, parser = build_security_analyzer(project_dir, security: security)
        analyzer.analyze(parser.parse).map { |result| [result.gem_name, result.severity, result.reasons.first.detail, result.locations.map { |place| [File.basename(place.path), place.line] }] }
      end
    end

    it "reports Ruby and Rails after their last day, and 90 days ahead" do
      files = { "Gemfile" => %(gem "rails", "8.0.5"\n), ".ruby-version" => "3.2.9\n", "Dockerfile" => "FROM ruby:3.1-slim\n" }

      expect(scan(files)).to eq(
        [["ruby", :warning, "Ruby 3.2 has not received security fixes since 2026-04-01", [[".ruby-version", 1]]],
         ["ruby", :warning, "Ruby 3.1 has not received security fixes since 2025-03-26", [["Dockerfile", 1]]],
         ["rails", :info, "Rails 8.0 receives security fixes only until 2027-01-31", [["Gemfile", 1]]]]
      )
      expect(scan(files, today: "2027-01-31").last).to include(:info)
      expect(scan(files, today: "2027-02-01").last).to include(:warning, "Rails 8.0 has not received security fixes since 2027-01-31")
      expect(scan(files, today: "2024-12-26").map(&:first)).to eq(["ruby"])
      expect(scan(files, today: "2024-12-25")).to be_empty
    end

    it "knows series that are older or newer than its data" do
      expect(scan({ "Gemfile" => %(gem "activerecord", "2.3.18"\n) })).to eq(
        [["activerecord", :warning, "Rails 2.3 no longer receives security fixes", [["Gemfile", 1]]]]
      )
      expect(scan({ "Gemfile" => %(gem "rails", "99.0.0"\n), ".ruby-version" => "99.1.0\n" })).to be_empty
    end

    it "names Rails once, even if only another gem needs it, and which series to take" do
      lock = "GEM\n  specs:\n    activerecord (7.0.8)\n    panel (1.0.0)\n      activerecord\n      rails\n    rails (7.0.8)\n      activerecord\n      railties\n    railties (7.0.8)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  panel\n"
      allow(Date).to receive(:today).and_return(Date.new(2026, 12, 28))
      reported = lambda do |settings|
        with_project({ "Gemfile" => %(gem "panel"\n), "Gemfile.lock" => lock, ".gemxray.yml" => settings }.merge(advisory_db_files(gem_name: "rack"))) do |dir|
          security = { enabled: true, advisory_db_path: File.join(dir, "advisory-db"), cache_ttl: 0 }
          GemXray::Scanner.new(build_config(dir, only: ["security"], security: security)).run.results
        end
      end
      results = reported.call("")

      expect(results.map(&:gem_name)).to eq(["rails"])
      expect(results.first.reasons.map(&:detail)).to eq(["Rails 7.0 has not received security fixes since 2025-04-01", "installed through panel -> rails"])
      expect(results.first.suggestion).to eq(
        "Upgrade Rails to a series with longer support: 8.1; to see which gems have to change first, run gemxray scan --only version --rails 8.1"
      )
      expect(reported.call("whitelist: [rails]\n")).to be_empty

      allow(Date).to receive(:today).and_return(Date.new(2099))
      expect(reported.call("").first.suggestion).to eq("Upgrade Rails to a series with longer support")
    end

    it "does not guess the version, and can be told to be quiet about a series" do
      expect(scan({ "Gemfile" => %(gem "rails", ">= 5.0"\nruby ">= 2.7"\n) })).to be_empty

      files = { "Gemfile" => %(gem "rails", "7.1.6"\n), ".ruby-version" => "3.1.6\n" }
      expect(scan(files, ignore: ["rails-7.1-eol"]).map(&:first)).to eq(["ruby"])
    end
  end

  it "leaves out advisories for JRuby unless the lockfile is for JRuby, too" do
    reported = lambda do |*platforms, platform: "jruby", name: "rack", ruby: ""|
      lockfile = "GEM\n  specs:\n    #{name} (2.0.8)\n\nPLATFORMS\n#{platforms.map { |item| "  #{item}\n" }.join}\nDEPENDENCIES\n  #{name}\n#{ruby}"
      files = { "Gemfile" => %(gem "#{name}", "2.0.8"\n), **(platforms.empty? ? {} : { "Gemfile.lock" => lockfile }) }
      with_project(files.merge(advisory_db_files(gem_name: name, scores: { platform: platform }))) do |project_dir|
        analyzer, parser = build_security_analyzer(project_dir)
        analyzer.analyze(parser.parse).map(&:gem_name)
      end
    end

    expect(reported.call("ruby", "x86_64-linux")).to be_empty
    expect(reported.call("ruby", "universal-java-21")).to eq(["rack"])
    expect(reported.call("java")).to eq(["rack"])
    expect(reported.call("ruby", ruby: "\nRUBY VERSION\n   ruby 3.4.0p0 (jruby 10.0.8.0)\n")).to eq(["rack"])
    expect(reported.call("ruby", name: "jruby-jars")).to eq(["jruby-jars"])
    expect(reported.call).to eq(["rack"])
    expect(reported.call("ruby", platform: "other")).to eq(["rack"])
  end

  it "reports vulnerable direct dependencies using the locked version" do
    with_project(
      {
        "Gemfile" => <<~RUBY,
          source "https://rubygems.org"

          gem "rack", "~> 2.0"
        RUBY
        "Gemfile.lock" => <<~LOCK
          GEM
            remote: https://rubygems.org/
            specs:
              rack (2.0.8)

          PLATFORMS
            ruby

          DEPENDENCIES
            rack (~> 2.0)

          BUNDLED WITH
             2.5.10
        LOCK
      }.merge(advisory_db_files(gem_name: "rack"))
    ) do |project_dir|
      analyzer, parser = build_security_analyzer(project_dir)

      results = analyzer.analyze(parser.parse)

      expect(results.length).to eq(1)
      expect(results.first.gem_name).to eq("rack")
      expect(results.first.gemfile_line).to eq(3)
      expect(results.first.severity).to eq(:danger)
      expect(results.first.reasons.first.type).to eq(:security_vulnerability)
      expect(results.first.reasons.first.detail).to include("rack 2.0.8 is affected by CVE-2020-8161")
      expect(results.first.suggestion).to include("Update rack")
    end
  end

  describe "Ruby itself" do
    def advisory(cve, *patched)
      { "advisory-db/rubies/ruby/CVE-#{cve}.yml" => { "engine" => "ruby", "cve" => cve, "title" => "Overflow", "patched_versions" => patched }.to_yaml }
    end

    def findings(files, **options)
      with_project({ "Gemfile" => "", "advisory-db/gems/rack/none" => "" }.merge(files)) do |project_dir|
        analyzer, parser = build_security_analyzer(project_dir, **options)
        [analyzer.analyze(parser.parse), analyzer.warnings]
      end
    end

    def reported(files, **options)
      findings(files, **options).first.map { |result| [result.gem_name, result.reasons.length, result.suggestion[/\AUpdate Ruby in .* to [\d.]+/]] }
    end

    let(:advisories) { advisory("2026-1", "~> 3.3.14", "~> 3.4.13", ">= 4.0.10").merge(advisory("2026-2", "~> 3.3.12", ">= 3.4.10")) }

    it "is checked in the version that the project sets" do
      results, = findings(advisories.merge(".ruby-version" => "3.4.9\n"))

      expect(results.map { |result| [result.gem_name, result.severity] }).to eq([["ruby", :danger]])
      expect(results.first.reasons.map(&:detail)).to include("ruby 3.4.9 is affected by CVE-2026-1 (Overflow); patched versions: ~> 3.3.14 or ~> 3.4.13 or >= 4.0.10")
      expect(results.first.suggestion).to eq("Update Ruby in .ruby-version to 3.4.13, the lowest listed version without known vulnerabilities")
      expect(reported(advisories.merge(".ruby-version" => "ruby-3.4.12"))).to eq([["ruby", 1, "Update Ruby in .ruby-version to 3.4.13"]])
      expect(reported(advisories.merge(".tool-versions" => "nodejs 24.1.0\nruby 3.2.11\n"))).to eq([["ruby", 2, "Update Ruby in .tool-versions to 3.3.14"]])
      expect(reported(advisories.merge("Gemfile" => %(ruby "3.3.13"), ".ruby-version" => "3.4.9"))).to eq([["ruby", 1, "Update Ruby in Gemfile to 3.3.14"]])
      expect(reported(advisories.merge("Gemfile" => %(ruby "~> 3.3"), ".ruby-version" => "3.3.13"))).to eq([["ruby", 1, "Update Ruby in .ruby-version to 3.3.14"]])
      expect(reported(advisories.merge("Gemfile" => %(ruby file: ".ruby-version"), ".ruby-version" => "3.3.13"))).to eq([["ruby", 1, "Update Ruby in .ruby-version to 3.3.14"]])
      expect(reported(advisories.merge("Gemfile" => %(ruby "3.3.13"), ".ruby-version" => "3.3.13"))).to eq([["ruby", 1, "Update Ruby in Gemfile and .ruby-version to 3.3.14"]])
      expect(reported(advisories.merge(".ruby-version" => "3.4.13"))).to eq([])
      expect(findings(advisory("2026-3").merge(".ruby-version" => "3.4.13")).first.first.suggestion).to end_with("as soon as a version without known vulnerabilities is listed")
    end

    it "is also checked in the version that a Dockerfile installs" do
      files = advisories.merge(".ruby-version" => "3.4.13", "Dockerfile" => "ARG RUBY_VERSION=3.4.12\n")

      expect(reported(files)).to eq([["ruby", 1, "Update Ruby in Dockerfile to 3.4.13"]])
      expect(reported(files.merge(".ruby-version" => "3.4.12"))).to eq([["ruby", 1, "Update Ruby in .ruby-version and Dockerfile to 3.4.13"]])
      expect(reported(files.merge(".ruby-version" => "3.4.9")).map(&:last)).to eq(["Update Ruby in .ruby-version to 3.4.13", "Update Ruby in Dockerfile to 3.4.13"])
    end

    it "is reported where the versions are" do
      places = lambda do |files|
        findings(advisories.merge(files)).first.flat_map { |result| result.locations.map { |location| [File.basename(location.path), location.line] } }
      end

      expect(places.call(".ruby-version" => "3.4.12\n", "Dockerfile" => "# syntax\nARG RUBY_VERSION=3.4.12\n")).to eq([[".ruby-version", 1], ["Dockerfile", 2]])
      expect(places.call("Gemfile" => %(# あ\n\nruby "3.4.12"\n))).to eq([["Gemfile", 3]])
      expect(places.call(".ruby-version" => "3.4.12".encode("utf-16").b)).to eq([[".ruby-version", 1]])
      expect(places.call("Dockerfile" => "# ruby 3.4.12\nARG NODE_VERSION=3.4.12\nARG RUBY_VERSION=3.4.12\n")).to eq([["Dockerfile", 3]])
      expect(places.call(".tool-versions" => "nodejs 3.4.12\nruby 3.4.12\n")).to eq([[".tool-versions", 2]])
      expect(places.call("Gemfile" => %(# 3.4.12\ngem "foo", "3.4.12"\nversion = "3.4.12"\nruby version\n))).to eq([["Gemfile", 3]])
    end

    it "does not suggest to change a Gemfile that does not set the version" do
      files = advisories.merge(".ruby-version" => "3.4.12")

      [%(gem "foo", "3.4.12"\n), %(ruby file: ".ruby-version"\ngem "foo", "3.4.12"\n), %(ruby ">= 3.4.12"\n)].each do |gemfile|
        expect(reported(files.merge("Gemfile" => gemfile)).map(&:last)).to eq(["Update Ruby in .ruby-version to 3.4.13"]), gemfile
      end
    end

    it "is not checked if its exact version is unknown" do
      lockfile = "GEM\n  specs:\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n\nRUBY VERSION\n   ruby 3.4.9p82\n"

      expect(reported(advisories)).to eq([])
      expect(reported(advisories.merge(".ruby-version" => "3.4"))).to eq([])
      expect(reported(advisories.merge(".ruby-version" => "jruby-9.4.5.0"))).to eq([])
      expect(reported(advisories.merge("Gemfile" => %(ruby "3.1.4", engine: "jruby", engine_version: "9.4.5.0"), ".ruby-version" => "3.4.9"))).to eq([])
      expect(reported(advisories.merge("Gemfile" => %(ruby "~> 3.4"), "Gemfile.lock" => lockfile))).to eq([])
    end

    it "can be left out with a comment" do
      reported = lambda do |gemfile|
        with_project(advisories.merge("Gemfile" => gemfile, "advisory-db/gems/rack/none" => "")) do |dir|
          security = { enabled: true, advisory_db_path: File.join(dir, "advisory-db") }
          report = GemXray::Scanner.new(build_config(dir, only: ["security"], security: security)).run
          [report.results.map(&:gem_name), report.warnings.grep(/no effect/).size]
        end
      end

      expect(reported.call(%(ruby "3.4.12" # gemxray:ignore security -- the image has the fixes\n))).to eq([[], 0])
      expect(reported.call(%(ruby "3.4.12" # gemxray:ignore unused\n))).to eq([["ruby"], 0])
      expect(reported.call(%(# gemxray:ignore security\nruby "3.4.12"\n))).to eq([["ruby"], 1])
    end

    it "leaves the gems that come with it to the versions in the lockfile" do
      files = advisory("2026-1", ">= 3.4.10").merge(advisory_db_files(gem_name: "resolv", cve: "2026-1", patched_versions: [">= 0.6.2"]), ".ruby-version" => "3.4.9")
      lockfile = ->(name) { { "Gemfile.lock" => "GEM\n  specs:\n    #{name} (0.6.2)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  #{name}\n" } }

      expect(reported(files.merge(lockfile.call("resolv")))).to eq([])
      expect(reported(files.merge(lockfile.call("rack"))).map(&:first)).to eq(["ruby"])
    end

    it "follows the settings" do
      files = advisories.merge(".ruby-version" => "3.4.9")
      security = ->(dir) { { enabled: true, advisory_db_path: File.join(dir, "advisory-db"), ignore: ["CVE-2026-1"] } }
      suggestion = with_project({ "Gemfile" => "" }.merge(files, "advisory-db/gems/rack/none" => "")) do |dir|
        analyzer, parser = build_security_analyzer(dir, security: security.call(dir))
        analyzer.analyze(parser.parse).first.suggestion
      end

      expect(suggestion).to start_with("Update Ruby in .ruby-version to 3.4.10,")
      expect(findings(files, whitelist: ["ruby"])).to match([[], [/no lockfile/, /skip gems with known vulnerabilities: ruby;/]])
    end
  end

  it "does not guess the version of a gem that is not locked" do
    versions = { %(gem "rack") => 0, %(gem "rack", "~> 2.0") => 0, %(gem "rack", "2.0.8") => 1 }

    versions.each do |gemfile, count|
      with_project({ "Gemfile" => gemfile }.merge(advisory_db_files(gem_name: "rack"))) do |project_dir|
        analyzer, parser = build_security_analyzer(project_dir)
        expect(analyzer.analyze(parser.parse).size).to eq(count), gemfile
      end
    end
  end

  it "lists the most severe vulnerabilities first" do
    advisories = [["2020-1", {}], ["2020-2", { cvss_v2: 3.9 }], ["2020-3", { cvss_v3: 9.8, cvss_v4: 6.9 }], ["2020-4", { cvss_v3: 9.0 }]]
    files = advisories.map { |cve, scores| advisory_db_files(gem_name: "rack", cve: cve, scores: scores) }.reduce(:merge)

    with_project({ "Gemfile" => 'gem "rack", "2.0.8"' }.merge(files)) do |project_dir|
      analyzer, parser = build_security_analyzer(project_dir)

      expect(analyzer.analyze(parser.parse).first.reasons.map(&:detail)).to match(
        [/CVE-2020-4 \(Vulnerable rack\), CVSS 9.0 critical; patched/, /CVE-2020-3 .*, CVSS 6.9 medium;/, /CVE-2020-2 .*, CVSS 3.9 low;/,
         /CVE-2020-1 \(Vulnerable rack\); patched/]
      )
      expect(analyzer.analyze(parser.parse).first.reasons.map { |reason| reason.to_h[:cvss] }).to eq([9.0, 6.9, 3.9, nil])
    end
  end

  it "only warns about scores below the configured one, but not about unknown scores" do
    severities = [[{ cvss_v3: 6.9 }], [{ cvss_v3: 7.0 }], [{}], [{ cvss_v3: 6.9 }, { cvss_v3: 9.8 }], [{ cvss_v3: 6.9 }, {}]].map do |advisories|
      files = advisories.map.with_index { |scores, index| advisory_db_files(gem_name: "rack", cve: "2020-#{index}", scores: scores) }.reduce(:merge)
      with_project({ "Gemfile" => 'gem "rack", "2.0.8"' }.merge(files)) do |project_dir|
        security = { enabled: true, advisory_db_path: File.join(project_dir, "advisory-db"), danger_cvss: 7 }
        analyzer, parser = build_security_analyzer(project_dir, security: security)
        analyzer.analyze(parser.parse).first.severity
      end
    end

    expect(severities).to eq(%i[warning danger danger danger danger])
  end

  it "reports vulnerable transitive dependencies from Gemfile.lock" do
    with_project(
      {
        "Gemfile" => <<~RUBY,
          source "https://rubygems.org"

          gem "parent_gem"
        RUBY
        "Gemfile.lock" => <<~LOCK
          GEM
            remote: https://rubygems.org/
            specs:
              parent_gem (1.0.0)
                vulnerable_dep
              vulnerable_dep (0.9.0)

          PLATFORMS
            ruby

          DEPENDENCIES
            parent_gem

          BUNDLED WITH
             2.5.10
        LOCK
      }.merge(advisory_db_files(gem_name: "vulnerable_dep", cve: "2024-0001", patched_versions: [">= 1.0.0"]))
    ) do |project_dir|
      analyzer, parser = build_security_analyzer(project_dir)

      results = analyzer.analyze(parser.parse)

      expect(results.map(&:gem_name)).to include("vulnerable_dep")
      result = results.find { |item| item.gem_name == "vulnerable_dep" }
      expect(result.gemfile_line).to be_nil
      expect(result.reasons.first.detail).to include("vulnerable_dep 0.9.0")
    end
  end

  it "suggests the lowest version that no known advisory affects" do
    lock = "GEM\n  remote: https://rubygems.org/\n  specs:\n    rack (2.0.8)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  rack\n"
    files = { "Gemfile" => %(source "https://rubygems.org"\ngem "rack"\n), "Gemfile.lock" => lock }
            .merge(advisory_db_files(gem_name: "rack", cve: "2020-1", patched_versions: ["~> 2.0.9", ">= 2.1.0"]))
            .merge(advisory_db_files(gem_name: "rack", cve: "2020-2", patched_versions: ["~> 2.0.9, >= 2.0.9.1", ">= 3.0.0.rc1"]))
            .merge(advisory_db_files(gem_name: "rack", cve: "2020-3", patched_versions: [">= 2.0.9.4"], unaffected_versions: ["< 2.0.9"]))

    with_project(files) do |project_dir|
      analyzer, parser = build_security_analyzer(project_dir)
      result = analyzer.analyze(parser.parse).first

      expect(result.reasons.map(&:detail)).to contain_exactly(
        include("CVE-2020-1", "patched versions: ~> 2.0.9 or >= 2.1.0"),
        include("CVE-2020-2", "patched versions: ~> 2.0.9, >= 2.0.9.1 or >= 3.0.0.rc1")
      )
      expect(result.suggestion).to eq(
        "Update rack to 2.0.9.4, the lowest listed version without known vulnerabilities: bundle update --conservative rack"
      )

      File.write(File.join(project_dir, "advisory-db/gems/rack/2020-4.yml"), "---\ngem: rack\ncve: 2020-4\ntitle: Open\n")
      expect(analyzer.analyze(parser.parse).first.suggestion).to eq(
        "Consider replacing rack, because no version of it without known vulnerabilities is listed; until then, bundle update --conservative rack " \
        "reduces the known vulnerabilities from 3 to 1; to accept the risk, set security.ignore: [CVE-2020-4]"
      )
    end
  end

  it "prefers the final release over the prerelease that an advisory names" do
    lock = "GEM\n  remote: https://rubygems.org/\n  specs:\n    rack (2.0.8)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  rack\n"
    files = { "Gemfile" => %(source "https://rubygems.org"\ngem "rack"\n), "Gemfile.lock" => lock }
            .merge(advisory_db_files(gem_name: "rack", patched_versions: [">= 3.0.0.rc1"]))
    with_project(files) do |project_dir|
      suggestion = lambda do |index|
        http = FakeHttp.new("https://index.rubygems.org/info/rack" => index)
        analyzer, parser = build_security_analyzer(project_dir, http: http)
        analyzer.analyze(parser.parse).first.suggestion
      end

      expect(suggestion.call("---\n3.0.0.rc1 |checksum:a\n3.0.0 |checksum:b\n")).to start_with("Update rack to 3.0.0,")
      expect(suggestion.call("---\n3.0.0.rc1 |checksum:a\n")).to start_with("Update rack to 3.0.0.rc1,")
    end
    with_project(files.merge(advisory_db_files(gem_name: "rack", patched_versions: ["~> 2.1.0.rc1", ">= 3.0.0"]))) do |project_dir|
      analyzer, parser = build_security_analyzer(project_dir)
      expect(analyzer.analyze(parser.parse).first.suggestion).to start_with("Update rack to 3.0.0,")
    end
  end

  it "prefers a higher fixed version that needs no change of other gems" do
    lock = "GEM\n  remote: https://rubygems.org/\n  specs:\n    jobs (1.0.0)\n    store (6.0.0)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  jobs\n  store\n"
    suggestion = lambda do |newer|
      files = { "Gemfile" => %(source "https://rubygems.org"\ngem "jobs"\ngem "store"\n), "Gemfile.lock" => lock }
              .merge(advisory_db_files(gem_name: "jobs", patched_versions: ["~> 1.1.0", ">= 2.0.0"]))
      index = { "jobs" => "1.0.0 |checksum:a\n1.1.0 store:< 5|checksum:b\n2.0.0 store:#{newer}|checksum:c\n", "store" => "4.0.0 |checksum:d\n6.0.0 |checksum:e\n" }
      with_project(files) do |project_dir|
        analyzer, parser = build_security_analyzer(project_dir, http: FakeHttp.new(index.transform_keys { |name| "https://index.rubygems.org/info/#{name}" }))
        analyzer.analyze(parser.parse).first.suggestion
      end
    end

    expect(suggestion.call(">= 5")).to eq("Update jobs to 2.0.0, the lowest listed version without known vulnerabilities that needs no other change: bundle update --conservative jobs")
    expect(suggestion.call("< 6")).to start_with("Update jobs to 1.1.0, the lowest listed version without known vulnerabilities; it also needs store < 5")
  end

  it "names the gems that the fixed version no longer installs" do
    specs = "    images (1.0.0)\n      magick\n      vips (>= 1)\n    magick (1.0.0)\n    vips (1.0.0)\n"
    suggestion = lambda do |fixed, gemfile: "", more: "", others: {}|
      lock = "GEM\n  remote: https://rubygems.org/\n  specs:\n#{specs}#{more}\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  images\n"
      files = { "Gemfile" => %(source "https://rubygems.org"\ngem "images"\n#{gemfile}), "Gemfile.lock" => lock }
              .merge(advisory_db_files(gem_name: "images", patched_versions: [">= 2.0.0"]))
      index = { "images" => "1.0.0 magick:>= 0,vips:>= 1|checksum:a\n2.0.0 #{fixed}|checksum:b\n", **others }
      with_project(files) do |project_dir|
        http = FakeHttp.new(index.transform_keys { |name| "https://index.rubygems.org/info/#{name}" })
        analyzer, parser = build_security_analyzer(project_dir, http: http)
        analyzer.analyze(parser.parse).first.suggestion[/vulnerabilities(.*)/, 1]
      end
    end
    note = ": bundle update --conservative images; 2.0.0 no longer installs %s, so add what you still need to the Gemfile"

    expect(suggestion.call("")).to eq(format(note, "magick and vips"))
    expect(suggestion.call("magick:>= 0")).to eq(format(note, "vips"))
    expect(suggestion.call("", gemfile: %(gem "vips"\n))).to eq(format(note, "magick"))
    expect(suggestion.call("", more: "    web (1.0.0)\n      vips\n")).to eq(format(note, "magick"))
    expect(suggestion.call("magick:>= 0,vips:>= 1")).to eq(": bundle update --conservative images")
    # The new dependency installs one of them, too.
    expect(suggestion.call("images-vips:>= 1", others: { "images-vips" => "1.0.0 vips:>= 1|checksum:c\n" })).to eq(format(note, "magick"))
  end

  it "tells what keeps Bundler from reaching the fixed version" do
    lock = "GEM\n  remote: https://rubygems.org/\n  specs:\n    jobs (1.0.0)\n    store (6.0.0)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  jobs\n  store\n"
    suggestion = lambda do |store, needed|
      files = { "Gemfile" => %(source "https://rubygems.org"\ngem "jobs"\n#{store}\n), "Gemfile.lock" => lock }
              .merge(advisory_db_files(gem_name: "jobs", patched_versions: [">= 1.1.0"]))
      index = { "jobs" => "1.0.0 |checksum:a\n1.1.0 store:#{needed}|checksum:b\n", "store" => "4.0.0 |checksum:c\n6.0.0 |checksum:d\n7.0.0 |checksum:e\n" }
      with_project(files) do |project_dir|
        http = FakeHttp.new(index.transform_keys { |name| "https://index.rubygems.org/info/#{name}" })
        analyzer, parser = build_security_analyzer(project_dir, http: http)
        analyzer.analyze(parser.parse).first.suggestion[/vulnerabilities(.*)/, 1]
      end
    end

    expect(suggestion.call(%(gem "store"), ">= 7&!= 7.0.1")).to eq(": bundle update --conservative jobs")
    expect(suggestion.call(%(gem "store", "~> 6.0"), ">= 7&!= 7.0.1")).to eq("; it also needs store >= 7, but the Gemfile requires ~> 6.0")
    # Bundler takes no step back on its own.
    expect(suggestion.call(%(gem "store"), "< 5")).to eq("; it also needs store < 5, but 6.0.0 is locked, so limit store in the Gemfile, too")
  end

  it "names each gem that stands in the way, but only one of those that belong to Rails" do
    lock = "GEM\n  remote: https://rubygems.org/\n  specs:\n    actionpack (7.0.8)\n    activerecord (7.0.8)\n    jobs (1.0.0)\n    store (6.0.0)\n\n" \
           "PLATFORMS\n  ruby\n\nDEPENDENCIES\n  actionpack\n  activerecord\n  jobs\n  store\n"
    gemfile = %(source "https://rubygems.org"\ngem "actionpack", "~> 7.0"\ngem "activerecord", "~> 7.0"\ngem "jobs"\ngem "store", "~> 6.0"\n)
    files = { "Gemfile" => gemfile, "Gemfile.lock" => lock }.merge(advisory_db_files(gem_name: "jobs", patched_versions: [">= 1.1.0"]))
    index = { "jobs" => "1.0.0 |checksum:a\n1.1.0 actionpack:>= 8,activerecord:>= 8,store:>= 7|checksum:b\n", "store" => "6.0.0 |checksum:c\n7.0.0 |checksum:d\n",
              "actionpack" => "7.0.8 |checksum:e\n8.0.0 |checksum:f\n", "activerecord" => "7.0.8 |checksum:g\n8.0.0 |checksum:h\n" }
    with_project(files) do |project_dir|
      analyzer, parser = build_security_analyzer(project_dir, http: FakeHttp.new(index.transform_keys { |name| "https://index.rubygems.org/info/#{name}" }))

      expect(analyzer.analyze(parser.parse).first.suggestion[/vulnerabilities(.*)/, 1]).to eq(
        "; it also needs actionpack >= 8, but the Gemfile requires ~> 7.0; it also needs store >= 7, but the Gemfile requires ~> 6.0"
      )
    end
  end

  it "does not ask RubyGems.org about a private gem that stands in the way" do
    lock = "GEM\n  remote: https://rubygems.org/\n  specs:\n    jobs (1.0.0)\n    store (6.0.0)\n\nGEM\n  remote: https://gems.example.com/\n  specs:\n" \
           "    internal (1.0.0)\n      store (~> 6.0)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  internal!\n  jobs\n  store\n"
    gemfile = %(source "https://rubygems.org"\ngem "jobs"\ngem "store"\nsource("https://gems.example.com") { gem "internal" }\n)
    files = { "Gemfile" => gemfile, "Gemfile.lock" => lock }.merge(advisory_db_files(gem_name: "jobs", patched_versions: [">= 1.1.0"]))
    index = { "jobs" => "1.0.0 |checksum:a\n1.1.0 store:>= 7|checksum:b\n", "store" => "6.0.0 |checksum:c\n7.0.0 |checksum:d\n",
              "internal" => "1.0.0 |checksum:e\n2.0.0 store:>= 7|checksum:f\n" }
    http = FakeHttp.new(index.transform_keys { |name| "https://index.rubygems.org/info/#{name}" })
    with_project(files) do |project_dir|
      analyzer, parser = build_security_analyzer(project_dir, http: http)

      expect(analyzer.analyze(parser.parse).first.suggestion).to end_with("; it also needs store >= 7, but internal requires ~> 6.0")
      expect(http.requests.grep(/internal/)).to be_empty
    end
  end

  it "follows what the needed versions need, but not without end" do
    suggestion = lambda do |length, gemfile = %(gem "g#{length}", "~> 1.0")|
      names = (0..length).map { |number| "g#{number}" }
      lock = "GEM\n  remote: https://rubygems.org/\n  specs:\n#{names.map { |name| "    #{name} (1.0.0)\n" }.join}" \
             "    other (1.0.0)\n      g#{length} (< 2)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  g0\n  g#{length}\n  other\n"
      files = { "Gemfile" => %(source "https://rubygems.org"\ngem "g0"\ngem "other"\n#{gemfile}\n), "Gemfile.lock" => lock }
              .merge(advisory_db_files(gem_name: "g0", patched_versions: [">= 2.0.0"]))
      index = names.zip(names.drop(1)).to_h { |name, needed| ["https://index.rubygems.org/info/#{name}", "1.0.0 |checksum:a\n2.0.0 #{"#{needed}:>= 2" if needed}|checksum:b\n"] }
      index["https://index.rubygems.org/info/other"] = "1.0.0 g#{length}:< 2|checksum:a\n"
      with_project(files) do |project_dir|
        analyzer, parser = build_security_analyzer(project_dir, http: FakeHttp.new(index))
        analyzer.analyze(parser.parse).first.suggestion[/vulnerabilities(.*)/, 1]
      end
    end

    expect(suggestion.call(4)).to eq("; it also needs g1 >= 2, which needs g2 >= 2, which needs g3 >= 2, which needs g4 >= 2, but the Gemfile requires ~> 1.0")
    expect(suggestion.call(5)).to eq(": bundle update --conservative g0")
    # Bundler may take another version of g1, so what other gems require is no reliable obstacle further down.
    expect(suggestion.call(1, "")).to eq("; it also needs g1 >= 2, but other requires < 2")
    expect(suggestion.call(2, "")).to eq(": bundle update --conservative g0")
  end

  it "reports a gem even if the Gemfile has no valid version for it" do
    files = { "Gemfile" => %(source "https://rubygems.org"\ngem "rack", "oops"\n), "Gemfile.lock" => "GEM\n  remote: https://rubygems.org/\n  specs:\n    rack (2.0.8)\n\nDEPENDENCIES\n  rack\n" }
    with_project(files.merge(advisory_db_files(gem_name: "rack"))) do |project_dir|
      analyzer, parser = build_security_analyzer(project_dir)

      expect(analyzer.analyze(parser.parse).first.suggestion).to end_with("bundle update --conservative rack")
    end
  end

  it "passes over what a newer version of a gem needs if the locked one will do" do
    lock = "GEM\n  remote: https://rubygems.org/\n  specs:\n    engine (8.0.0)\n    jobs (1.0.0)\n    store (6.0.0)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  engine\n  jobs\n  store\n"
    suggestion = lambda do |needed|
      files = { "Gemfile" => %(source "https://rubygems.org"\ngem "engine", "~> 8.0"\ngem "jobs"\ngem "store"\n), "Gemfile.lock" => lock }
              .merge(advisory_db_files(gem_name: "jobs", patched_versions: [">= 1.1.0"]))
      index = { "jobs" => "1.0.0 |checksum:a\n1.1.0 store:#{needed}|checksum:b\n", "store" => "6.0.0 |checksum:c\n7.0.0 engine:>= 9|checksum:d\n",
                "engine" => "8.0.0 |checksum:e\n9.0.0 |checksum:f\n" }
      with_project(files) do |project_dir|
        analyzer, parser = build_security_analyzer(project_dir, http: FakeHttp.new(index.transform_keys { |name| "https://index.rubygems.org/info/#{name}" }))
        analyzer.analyze(parser.parse).first.suggestion[/vulnerabilities(.*)/, 1]
      end
    end

    expect(suggestion.call(">= 6")).to eq(": bundle update --conservative jobs")
    expect(suggestion.call(">= 8")).to eq(": bundle update --conservative jobs")
    expect(suggestion.call(">= 7")).to eq("; it also needs store >= 7, which needs engine >= 9, but the Gemfile requires ~> 8.0")
  end

  it "updates gems together that are released together" do
    lock = <<~LOCK
      GEM
        remote: https://rubygems.org/
        specs:
          activerecord (6.1.3)
          other (1.0.0)
            activerecord (>= 5)
          rails (6.1.3)
            activerecord (= 6.1.3)

      PLATFORMS
        ruby

      DEPENDENCIES
        other
        rails
    LOCK
    report = lambda do |rails, *patched|
      files = { "Gemfile" => %(source "https://rubygems.org"\ngem "other"\n#{rails}\n), "Gemfile.lock" => lock }
      patched.each.with_index(1) { |versions, number| files.merge!(advisory_db_files(gem_name: "activerecord", cve: "2020-#{number}", patched_versions: versions)) }
      with_project(files) do |project_dir|
        config = build_config(project_dir, only: ["security"], security: { advisory_db_path: File.join(project_dir, "advisory-db") })
        allow(GemXray::HttpClient).to receive(:new).and_return(http = FakeHttp.new)
        allow(http).to receive_messages(close: nil, failure_messages: [])
        Dir.chdir(project_dir) { GemXray::Scanner.new(config).run }
      end
    end
    suggestion = ->(*args) { report.call(*args).results.first.suggestion[/vulnerabilities(.*)/, 1] }

    expect(suggestion.call(%(gem "rails", "~> 6.1.3"), [">= 6.1.7"])).to eq(": bundle update --conservative rails")
    expect(suggestion.call(%(gem "rails", "~> 6.1.3"), ["~> 6.1.7", ">= 7.0.1"], [">= 7.0.2"])).to eq(
      "; what requires an older version has to change too: the entry of rails in the Gemfile (~> 6.1.3); " \
      "until then, bundle update --conservative rails reduces the known vulnerabilities from 2 to 1"
    )
    expect(suggestion.call(%(gem "rails", "6.1.3"), [">= 6.1.7"])).to eq("; what requires an older version has to change too: the entry of rails in the Gemfile (= 6.1.3)")
  end

  it "suggests a version that fixes all gems that are released together" do
    lock = <<~LOCK
      GEM
        remote: https://rubygems.org/
        specs:
          actionpack (6.1.3)
          activerecord (6.1.3)
          other (6.1.3)
          rails (6.1.3)
            actionpack (= 6.1.3)
            activerecord (= 6.1.3)

      PLATFORMS
        ruby

      DEPENDENCIES
        other
        rails
    LOCK
    held_back = []
    suggestions = lambda do |rails|
      files = { "Gemfile" => %(source "https://rubygems.org"\ngem "other"\n#{rails}\n), "Gemfile.lock" => lock }
      { "activerecord" => ["~> 6.1.7", ">= 7.1.5"], "actionpack" => [">= 8.0.5"], "other" => [">= 9"] }.each.with_index(1) do |(name, versions), number|
        files.merge!(advisory_db_files(gem_name: name, cve: "2020-#{number}", patched_versions: versions))
      end
      with_project(files) do |project_dir|
        config = build_config(project_dir, only: ["security"], security: { advisory_db_path: File.join(project_dir, "advisory-db") })
        allow(GemXray::HttpClient).to receive(:new).and_return(http = FakeHttp.new)
        allow(http).to receive_messages(close: nil, failure_messages: [])
        report = GemXray::Scanner.new(config).run
        held_back << report.held_back_by
        report.results.to_h { |result| [result.gem_name, result.suggestion[/to (.*?)[:;]/, 1]] }
      end
    end

    lowest = "the lowest listed version without known vulnerabilities"
    expect(suggestions.call(%(gem "rails", "6.1.3"))).to eq(
      "activerecord" => "8.0.5, #{lowest} in the gems that are released with it", "actionpack" => "8.0.5, #{lowest}", "other" => "9, #{lowest}"
    )
    expect(held_back.last).to eq(["rails"])
    expect(suggestions.call(%(gem "rails", "~> 6.1.3"))).to include("activerecord" => "6.1.7, #{lowest}")
  end

  it "leaves out limits of gems that Bundler updates as well" do
    lock = <<~LOCK
      GEM
        remote: https://rubygems.org/
        specs:
          core (1.0.0)
          pages (1.0.0)
            core (= 1.0.0)
            views (= 1.0.0)
          theme (1.0.0)
            pages (< 2)
          views (1.0.0)
            core (= 1.0.0)

      PLATFORMS
        ruby

      DEPENDENCIES
        pages
        theme
    LOCK
    index = {
      "core" => "1.0.0 |checksum:a\n2.0.0 |checksum:b\n",
      "pages" => "1.0.0 core:= 1.0.0,views:= 1.0.0|checksum:c\n2.0.0 core:= 2.0.0,views:= 2.0.0|checksum:d\n",
      "theme" => "1.0.0 pages:< 2|checksum:e\n1.1.0 pages:< 3|checksum:f\n",
      "views" => "1.0.0 core:= 1.0.0|checksum:g\n2.0.0 core:= 2.0.0|checksum:h\n"
    }.transform_keys { |name| "https://index.rubygems.org/info/#{name}" }
    suggestion = lambda do |theme|
      files = { "Gemfile" => %(source "https://rubygems.org"\ngem "pages"\n#{theme}\n), "Gemfile.lock" => lock }
              .merge(advisory_db_files(gem_name: "pages", patched_versions: [">= 2.0.0"]))
      with_project(files) do |project_dir|
        config = build_config(project_dir, only: ["security"], security: { advisory_db_path: File.join(project_dir, "advisory-db") })
        allow(GemXray::HttpClient).to receive(:new).and_return(http = FakeHttp.new(index))
        allow(http).to receive_messages(close: nil, failure_messages: [])
        Dir.chdir(project_dir) { GemXray::Scanner.new(config).run }.results.first.suggestion[/vulnerabilities(.*)/, 1]
      end
    end

    expect(suggestion.call(%(gem "theme"))).to eq(": bundle update --conservative pages")
    expect(suggestion.call(%(gem "theme", "~> 1.0.0"))).to eq("; what requires an older version has to change too: the entry of theme in the Gemfile (~> 1.0.0)")
  end

  it "does not suggest an update for gems that do not come from a gem server" do
    suggestion = lambda do |option, source|
      lock = "#{source}  specs:\n    rack (2.0.8)\n\nGEM\n  remote: https://rubygems.org/\n  specs:\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  rack!\n"
      files = { "Gemfile" => %(source "https://rubygems.org"\ngem "rack", #{option}\n), "Gemfile.lock" => lock }.merge(advisory_db_files(gem_name: "rack"))
      with_project(files) do |project_dir|
        analyzer, parser = build_security_analyzer(project_dir)
        analyzer.analyze(parser.parse).first.suggestion[/vulnerabilities(.*)/, 1]
      end
    end

    expect(suggestion.call('git: "https://example.test/rack.git"', "GIT\n  remote: https://example.test/rack.git\n  revision: abc123\n"))
      .to eq("; it comes from Git, so change its branch, tag, or ref in the Gemfile, or make sure that the commit has the fixes")
    expect(suggestion.call('path: "vendor/rack"', "PATH\n  remote: vendor/rack\n")).to eq("; it is in a local directory, so change it there")
  end

  it "does not report patched versions" do
    with_project(
      {
        "Gemfile" => <<~RUBY,
          source "https://rubygems.org"

          gem "rack", "~> 2.0"
        RUBY
        "Gemfile.lock" => <<~LOCK
          GEM
            remote: https://rubygems.org/
            specs:
              rack (2.0.9)

          PLATFORMS
            ruby

          DEPENDENCIES
            rack (~> 2.0)

          BUNDLED WITH
             2.5.10
        LOCK
      }.merge(advisory_db_files(gem_name: "rack"))
    ) do |project_dir|
      analyzer, parser = build_security_analyzer(project_dir)

      expect(analyzer.analyze(parser.parse)).to be_empty
    end
  end

  it "skips whitelisted gems, but tells when this hides vulnerabilities" do
    with_project(
      {
        "Gemfile" => <<~RUBY,
          source "https://rubygems.org"

          gem "rack", "~> 2.0"
        RUBY
        "Gemfile.lock" => <<~LOCK
          GEM
            remote: https://rubygems.org/
            specs:
              rack (2.0.8)

          PLATFORMS
            ruby

          DEPENDENCIES
            rack (~> 2.0)

          BUNDLED WITH
             2.5.10
        LOCK
      }.merge(advisory_db_files(gem_name: "rack"))
    ) do |project_dir|
      warnings_with = lambda do |**options|
        analyzer, parser = build_security_analyzer(project_dir, **options)
        expect(analyzer.analyze(parser.parse)).to be_empty
        analyzer.warnings
      end

      expect(warnings_with.call(whitelist: ["rack"])).to contain_exactly(/skip gems with known vulnerabilities: rack;/)
      expect(warnings_with.call(overrides: { rack: { severity: "ignore" } }).size).to eq(1)
      expect(warnings_with.call(overrides: { rack: { severity: "ignore", ignore: ["security"] } })).to be_empty
    end
  end

  it "hides passwords in warnings, even with an @ that Bundler does not accept" do
    with_project("Gemfile" => %(source "http://shop:hun@ter2@gems.example.test"\ngem "rake"\n)) do |dir|
      warnings = GemXray::Scanner.new(build_config(dir, only: ["security"])).run.warnings.join("\n")

      expect(warnings).to include("http://***@gems.example.test", "http://gems.example.test is not encrypted")
      expect(warnings).not_to match(/hun|ter2/)
    end
  end

  it "warns about sources that are not encrypted" do
    with_project("Gemfile" => %(source "http://rubygems.org"\n), "Gemfile.lock" => "GEM\n  specs:\n    rack (3.0)\n", "advisory-db/gems/x/y.yml" => "") do |dir|
      analyzer, parser = build_security_analyzer(dir)
      analyzer.analyze(parser.parse)

      expect(analyzer.warnings).to contain_exactly(%r{\Ahttp://rubygems\.org is not encrypted})
    end
  end

  it "checks the version of Bundler that the lockfile asks for" do
    findings = lambda do |version, **options|
      lock = "GEM\n  specs:\n    rake (13.0.0)\n\nDEPENDENCIES\n  rake\n#{"\nBUNDLED WITH\n   #{version}\n" if version}"
      files = advisory_db_files(gem_name: "bundler", cve: "2020-36327", patched_versions: ["= 2.2.10", ">= 2.2.18"])
      with_project(files.merge("Gemfile" => %(gem "rake"\n), "Gemfile.lock" => lock)) do |dir|
        analyzer, parser = build_security_analyzer(dir, **options)
        [analyzer.analyze(parser.parse), analyzer.warnings]
      end
    end

    (result,), = findings.call("2.1.4")
    expect(result).to have_attributes(
      gem_name: "bundler", severity: :danger, gemfile_line: 9, cleanup_candidate?: false,
      suggestion: "Update Bundler in Gemfile.lock: bundle update --bundler (2.2.10 is the lowest listed version without known vulnerabilities)"
    )
    expect(File.basename(result.gemfile_path)).to eq("Gemfile.lock")
    expect(result.reasons.first.detail).to start_with("bundler 2.1.4 is affected by CVE-2020-36327")
    expect(findings.call("2.2.18")).to eq([[], []])
    expect(findings.call(nil)).to eq([[], []])
    expect(findings.call("2.1.4", whitelist: ["bundler"])).to match([[], [/skip gems with known vulnerabilities: bundler;/]])
  end

  it "warns about gems that the lockfile does not know yet" do
    lock = "GEM\n  specs:\n    rake (13.0.0)\n\nDEPENDENCIES\n  rake\n  wdm\n"
    warnings = lambda do |gemfile, **options|
      with_project("Gemfile" => gemfile, "Gemfile.lock" => lock, "advisory-db/gems/x/y.yml" => "") do |dir|
        analyzer, parser = build_security_analyzer(dir, **options)
        analyzer.analyze(parser.parse)
        analyzer.warnings
      end
    end
    # Bundler lists gems for other platforms only among the dependencies.
    current = %(gem "rake"\ngem "wdm", platforms: :windows\ngem "ox" if ENV["NEVER_SET"]\n)

    expect(warnings.call(current)).to be_empty
    expect(warnings.call(%(#{current}gem "rack"\ngem "mail"\n), whitelist: ["mail"]))
      .to match([/\AGemfile\.lock lacks gems of the Gemfile, so they were not checked for vulnerabilities: rack; run `bundle install --gemfile .*Gemfile"?` and scan again\z/])
    expect(warnings.call(%(#{current}raise "x"\n))).to be_empty
  end

  it "warns that only exact versions can be checked without a lockfile" do
    with_project({ "Gemfile" => %(gem "rack", "2.0.8"\ngem "rake"\n) }.merge(advisory_db_files(gem_name: "rack"))) do |project_dir|
      analyzer, parser = build_security_analyzer(project_dir)

      expect(analyzer.analyze(parser.parse).map(&:gem_name)).to eq(["rack"])
      expect(analyzer.warnings).to include(/there is no lockfile/)
    end
  end

  it "leaves out ignored advisories by any of their identifiers" do
    lock = "GEM\n  remote: https://rubygems.org/\n  specs:\n    rack (2.0.8)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  rack\n"
    files = { "Gemfile" => %(source "https://rubygems.org"\ngem "rack"\n), "Gemfile.lock" => lock }
    with_project(files.merge(advisory_db_files(gem_name: "rack", scores: { ghsa: "abcd-1234-efgh", osvdb: 42 }))) do |project_dir|
      count = lambda do |ignore|
        security = { advisory_db_path: File.join(project_dir, "advisory-db"), ignore: ignore }
        analyzer, parser = build_security_analyzer(project_dir, security: security)
        analyzer.analyze(parser.parse).length
      end

      expect(count.call(["CVE-2000-0001"])).to eq(1)
      expect(["cve-2020-8161", "GHSA-abcd-1234-efgh", "OSVDB-42"].map { |identifier| count.call([identifier]) }).to eq([0, 0, 0])
    end
  end

  describe "indirect dependencies" do
    def scan_rack(gemfile, specs, more = {})
      direct = gemfile.scan(/gem "([^"]+)"/).flatten.map { |name| "  #{name}\n" }.join
      lock = "GEM\n  remote: https://rubygems.org/\n  specs:\n#{specs.gsub(/^/, '    ')}\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n#{direct}"
      files = { "Gemfile" => %(source "https://rubygems.org"\n#{gemfile}), "Gemfile.lock" => lock }.merge(more)
      with_project(files.merge(advisory_db_files(gem_name: "rack", patched_versions: [">= 2.1.0"]))) do |dir|
        config = build_config(dir, only: ["security"], security: { advisory_db_path: File.join(dir, "advisory-db") })
        return Dir.chdir(dir) { GemXray::Scanner.new(config).run }.results.first
      end
    end

    it "names the Gemfile entry that installs them, preferably outside development" do
      specs = "console (1.0.0)\n  rack\ndashboard (1.0.0)\n  sinatra\nrack (2.0.8)\nsinatra (2.0.0)\n  rack\n"

      result = scan_rack(%(gem "console", group: :development\ngem "dashboard"\n), specs)
      expect(result.reasons.map(&:detail)).to include("installed through dashboard -> sinatra -> rack")
      expect(result.suggestion).to end_with(": bundle update --conservative rack")

      result = scan_rack(%(gem "console", group: :development\n), "console (1.0.0)\n  rack\nrack (2.0.8)\n")
      expect(result.reasons.map(&:detail)).to include("installed through console -> rack")
    end

    it "suggests to replace the entry that installs a gem without a fix" do
      specs = "proofer (1.0.0)\n  reader\nreader (2.0.0)\n"
      open = { "advisory-db/gems/reader/2026-1.yml" => "---\ngem: reader\ncve: 2026-1\ntitle: Open\n" }

      expect(scan_rack(%(gem "proofer"\n), specs, open).suggestion).to eq(
        "Consider replacing proofer, which installs reader, because no version of it without known vulnerabilities is listed; " \
        "to accept the risk, set security.ignore: [CVE-2026-1]"
      )
    end

    it "tells how many vulnerabilities an update fixes that the requirements allow" do
      advisories = { "2020-1" => [">= 2.0.9"], "2020-2" => ["~> 2.0.9", ">= 2.1.0"], "2020-3" => [">= 3.0.0"] }
      suggestion = lambda do |requirement|
        files = advisories.map { |cve, patched| advisory_db_files(gem_name: "rack", cve: cve, patched_versions: patched) }.reduce(:merge)
        with_project(files.merge("Gemfile" => %(gem "rack", "#{requirement}"\n), "Gemfile.lock" => "GEM\n  specs:\n    rack (2.0.8)\n")) do |dir|
          analyzer, parser = build_security_analyzer(dir)
          analyzer.analyze(parser.parse).first.suggestion
        end
      end

      expect(suggestion.call("~> 2.0.1"))
        .to end_with("the Gemfile (~> 2.0.1); until then, bundle update --conservative rack reduces the known vulnerabilities from 3 to 1")
      expect(suggestion.call("< 2.0.9")).to end_with("the Gemfile (< 2.0.9)")
      expect(suggestion.call(">= 2")).to end_with("without known vulnerabilities: bundle update --conservative rack")
    end

    it "prefers a fixed version that the requirements allow, or else the lowest" do
      files = advisory_db_files(gem_name: "rack", patched_versions: ["~> 2.0.9", ">= 2.1.1"])
      suggestion = lambda do |gemfile, specs|
        with_project(files.merge("Gemfile" => gemfile, "Gemfile.lock" => "GEM\n  specs:\n#{specs}")) do |dir|
          analyzer, parser = build_security_analyzer(dir)
          analyzer.analyze(parser.parse).first.suggestion
        end
      end

      expect(suggestion.call(%(gem "rack", "!= 2.0.9"\n), "    rack (2.0.8)\n"))
        .to eq("Update rack to 2.1.1, the lowest listed version without known vulnerabilities that needs no other change: bundle update --conservative rack")
      expect(suggestion.call(%(gem "a"\ngem "rack", "2.0.8"\n), "    a (1.0)\n      rack (!= 2.0.9)\n    rack (2.0.8)\n"))
        .to start_with("Update rack to 2.0.9, the lowest listed version")
    end

    it "considers the overrides of Bundler" do
      skip "Bundler #{Bundler::VERSION} has no overrides" unless Bundler::Dsl.method_defined?(:override)

      suggestion = lambda do |requirement, override, gem_name = "rack", field = "version"|
        files = advisory_db_files(gem_name: "rack", patched_versions: [">= 2.0.9"])
        gemfile = %(gem "rack", "#{requirement}"\noverride "#{gem_name}", #{field}: #{override}\n)
        with_project(files.merge("Gemfile" => gemfile, "Gemfile.lock" => "GEM\n  specs:\n    rack (2.0.8)\n")) do |dir|
          analyzer, parser = build_security_analyzer(dir)
          analyzer.analyze(parser.parse).first.suggestion
        end
      end

      expect(suggestion.call("2.0.8", '">= 2"')).to end_with("bundle update --conservative rack")
      expect(suggestion.call("< 2.0.9", ":ignore_upper")).to end_with("bundle update --conservative rack")
      expect(suggestion.call(">= 0", '"2.0.8"')).to end_with("the override in the Gemfile (= 2.0.8)")
      expect(suggestion.call("2.0.8", '">= 2"', "other")).to end_with("the Gemfile (= 2.0.8)")
      expect(suggestion.call("2.0.8", ":ignore_upper", "rack", "required_ruby_version")).to end_with("the Gemfile (= 2.0.8)")
    end

    it "names the override that puts an old version in the place of a dependency" do
      skip "Bundler #{Bundler::VERSION} has no such overrides" unless defined?(Bundler::Override) && Bundler::Override.respond_to?(:rewrite_dependencies)

      specs = "app (1.0.0)\n  other (>= 1)\nrack (2.0.8)\n"
      suggestion = ->(version) { scan_rack(%(gem "app"\noverride "other", with: "rack", in: "app"#{version}\n), specs).suggestion }

      expect(suggestion.call(', version: "2.0.8"')).to end_with("; what requires an older version has to change too: the override in the Gemfile (= 2.0.8)")
      expect(suggestion.call("")).to end_with("bundle update --conservative rack")
    end

    it "names the requirements that do not allow the fixed version" do
      specs = "adapter (1.0.0)\n  rack (< 2.1)\ndashboard (1.0.0)\n  adapter\n  rack (~> 2.0.1)\nother (1.0.0)\n  rack (>= 1)\nrack (2.0.8)\n"

      expect(scan_rack(%(gem "other"\ngem "dashboard"\n), specs).suggestion)
        .to end_with("; what requires an older version has to change too: dashboard (~> 2.0.1), adapter (< 2.1)")
      expect(scan_rack(%(gem "rack", "= 2.0.8"\n), "rack (2.0.8)\n").suggestion).to end_with("change too: the Gemfile (= 2.0.8)")

      parents = (1..5).map { |number| "gem#{number} (1.0.0)\n  rack (= 2.0.8)\n" }.join
      expect(scan_rack(%(gem "gem5"\n), "#{parents}rack (2.0.8)\n").suggestion)
        .to end_with("change too: gem5 (= 2.0.8), gem1 (= 2.0.8), gem2 (= 2.0.8), 2 more")
    end
  end
end
