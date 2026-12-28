# frozen_string_literal: true

RSpec.describe GemXray::Config do
  describe ".load" do
    it "reads settings in the encodings that editors and PowerShell write" do
      settings = "whitelist: [rack] # é\r\n"
      [settings, "\uFEFF#{settings}", "\uFEFF#{settings}".encode("utf-16le"), settings.encode("iso-8859-1")].each do |content|
        with_project("Gemfile" => "") do |dir|
          File.binwrite(File.join(dir, ".gemxray.yml"), content)

          expect(described_class.load(gemfile_path: File.join(dir, "Gemfile"), config_path: File.join(dir, ".gemxray.yml")).whitelist).to eq(["rack"])
        end
      end
    end

    it "returns a Config with defaults when no options given" do
      config = described_class.load(gemfile_path: "/tmp/Gemfile")

      expect(config.format).to eq("terminal")
      expect(config.severity_threshold).to eq(:info)
      expect(config.ci_fail_threshold).to eq(:warning)
      expect(config.whitelist).to eq([])
      expect(config.redundant_depth).to eq(2)
      expect(config.auto_fix?).to be false
      expect(config.dry_run?).to be false
      expect(config.ci?).to be false
      expect(config.comment?).to be false
      expect(config.bundle_install?).to be false
    end

    it "finds the Gemfile and its settings from a subdirectory, but not outside the repository" do
      files = {
        "Gemfile" => "", "app/.git/HEAD" => "", "app/Gemfile" => "", "app/.gemxray.yml" => "whitelist: [rack]\n", "app/lib/a.rb" => "",
        "bare/.git/HEAD" => "", "plain/a.rb" => ""
      }
      with_project(files) do |dir|
        load_in = ->(path) { Dir.chdir(File.join(dir, path)) { described_class.load } }
        root = File.realpath(dir)

        expect(load_in.call("app/lib")).to have_attributes(gemfile_path: "#{root}/app/Gemfile", whitelist: ["rack"])
        expect(load_in.call("app")).to have_attributes(gemfile_path: "#{root}/app/Gemfile", config_path: ".gemxray.yml", whitelist: ["rack"])
        expect(load_in.call("bare").gemfile_path).to eq("#{root}/bare/Gemfile")
        expect(load_in.call("plain").gemfile_path).to eq("#{root}/plain/Gemfile")
      end
    end

    it "prefers the settings in the current directory to those next to the Gemfile" do
      with_project("api/Gemfile" => "", "api/.gemxray.yml" => "whitelist: [rack]\n") do |dir|
        Dir.chdir(dir) do
          expect(described_class.load(gemfile_path: "api/Gemfile").whitelist).to eq(["rack"])
          File.write(".gemxray.yml", "whitelist: [puma]\n")
          expect(described_class.load(gemfile_path: "api/Gemfile").whitelist).to eq(["puma"])
        end
      end
    end

    it "also reads .gemxray.yaml" do
      with_project("api/Gemfile" => "", "api/.gemxray.yaml" => "whitelist: [rack]\n") do |dir|
        Dir.chdir(dir) do
          load = -> { described_class.load(gemfile_path: "api/Gemfile").whitelist }

          expect(load.call).to eq(["rack"])
          File.write("api/.gemxray.yml", "whitelist: [rake]\n")
          expect(load.call).to eq(["rake"])
          File.write(".gemxray.yaml", "whitelist: [puma]\n")
          expect(load.call).to eq(["puma"])
        end
      end
    end

    it "does not take a broken link for missing settings", skip: Gem.win_platform? do
      with_project("Gemfile" => "") do |dir|
        File.symlink("nowhere.yml", File.join(dir, ".gemxray.yml"))

        expect { Dir.chdir(dir) { described_class.load } }.to raise_error(GemXray::Error, ".gemxray.yml is a link to a file that does not exist")
      end
    end

    it "merges CLI options over defaults" do
      config = described_class.load(
        gemfile_path: "/tmp/Gemfile",
        format: "json",
        severity: "warning",
        ci_fail_on: "danger",
        auto_fix: true,
        dry_run: true
      )

      expect(config.format).to eq("json")
      expect(config.severity_threshold).to eq(:warning)
      expect(config.ci_fail_threshold).to eq(:danger)
      expect(config.auto_fix?).to be true
      expect(config.dry_run?).to be true
    end

    it "loads config from YAML file" do
      with_project(
        "Gemfile" => 'source "https://rubygems.org"',
        ".gemxray.yml" => <<~YAML
          ci: true
          ci_fail_on: warning
          whitelist:
            - bootsnap
            - tzinfo-data
          overrides:
            puma:
              severity: ignore
        YAML
      ) do |dir|
        config = build_config(dir)

        expect(config.ci?).to be true
        expect(config.ci_fail_threshold).to eq(:warning)
        expect(config.whitelist).to include("bootsnap", "tzinfo-data")
        expect(config.ignore_gem?("puma")).to be true
      end
    end

    def load_yaml(content)
      with_project("Gemfile" => "", ".gemxray.yml" => content) { |dir| build_config(dir) }
    end

    it "rejects config files that cannot be used" do
      expect { described_class.load(config_path: "/nonexistent.yml") }.to raise_error(GemXray::Error, /not found/)
      expect { load_yaml("whitelist: [a\n") }.to raise_error(GemXray::Error, /not valid YAML/)
      expect { load_yaml("- a\n") }.to raise_error(GemXray::Error, /must contain a mapping/)
      expect { load_yaml("overrides:\n  rake: ignore\n") }.to raise_error(GemXray::Error, /overrides.rake must be a mapping/)
      expect { load_yaml("security:\n  danger_cvss: high\n") }.to raise_error(GemXray::Error, /danger_cvss must be a number/)
      expect { load_yaml("security:\n  danger_cvss: 10.1\n") }.to raise_error(GemXray::Error, /danger_cvss must be a number from 0 to 10/)
      expect([0, 10].map { |score| load_yaml("security:\n  danger_cvss: #{score}\n").security_danger_cvss }).to eq([0, 10])
      expect { load_yaml("security: false\n") }.to raise_error(GemXray::Error, /\Asecurity must be a mapping with settings such as "enabled"/)
      expect { load_yaml("security:\n  enabled: 1\n") }.to raise_error(GemXray::Error, /\Asecurity.enabled must be true or false/)
      expect { load_yaml("unmaintained:\n  threshold_days: two\n") }.to raise_error(GemXray::Error, /\Aunmaintained.threshold_days must be a whole number/)
      ["github:\n  base_branch: 1.10", "archive:\n  github_token_env: 1", "security:\n  advisory_db_path: true"].each do |yaml|
        expect { load_yaml(yaml) }.to raise_error(GemXray::Error, /\A[\w.]+ must be text, in quotes if it looks like a number\z/), yaml
      end
      with_project("a.yml" => "gemfile_path: [Gemfile]\n") do |dir|
        expect { described_class.load(config_path: File.join(dir, "a.yml")) }.to raise_error(GemXray::Error, /\Agemfile_path must be text/)
      end
    end

    it "copes with names and labels that YAML does not read as text" do
      config = load_yaml("on: 1\n1: 2\ngithub:\n  labels: [1.0]\n  reviewers: 7\nlicense:\n  allowed: [MIT, 2.0]\n")

      expect(config.warnings).to contain_exactly(/: true\z/, /: 1\z/)
      expect(config.github_labels).to include("1.0")
      expect(config.github_reviewers).to eq(["7"])
      expect(config.license_allowed).to eq(["MIT", "2.0"])
    end

    it "keeps the defaults of settings that are left empty" do
      config = load_yaml("overrides:\ngithub:\nwhitelist:\nsecurity:\n  enabled:\nunmaintained:\n  threshold_days:\n")

      expect(config.security_enabled?).to be(true)
      expect(config.unmaintained_threshold_days).to eq(730)

      expect(config.github_per_gem?).to be(false)
      expect(config.ignore_gem?("rake")).to be_falsey
    end

    it "warns about settings it does not know" do
      warnings = load_yaml("version: 1\nlicence:\n  enabled: false\nlicense:\n  allow: [MIT]\noverrides:\n  rack:\n    ignored: [unused]\nfoo: 1\n").warnings

      expect(warnings).to contain_exactly(
        /: licence \(did you mean license\?\)\z/, /: license\.allow \(did you mean license\.allowed\?\)\z/,
        /: overrides\.rack\.ignored \(did you mean overrides\.rack\.ignore\?\)\z/, /: foo\z/
      )
    end

    it "ships a template that changes nothing until its valid examples are uncommented" do
      settings = ->(config) { config.instance_variables.to_h { |name| [name, config.instance_variable_get(name)] }.except(:@config_path, :@gemfile_path) }
      examples = load_yaml(described_class::TEMPLATE.gsub(/^#(?! )/, "").gsub(/^#  /, "  "))

      expect(settings.call(load_yaml(described_class::TEMPLATE))).to eq(settings.call(load_yaml("")))
      expect(examples.warnings).to be_empty
      expect(examples.ignored_analyzers("rqrcode")).to eq([:unused])
      expect(examples.license_allowed).to include("MIT")
    end

    it "warns about misspelled gem names only" do
      config = described_class.load(
        gemfile_path: "/tmp/Gemfile", whitelist: %w[sidekik Rails csv puma activemodel], overrides: { nokogir: { severity: "info" }, "aws-sdk-s3": {} }
      )

      expect(config.misspelled_gem_warnings(%w[sidekiq rails nokogiri puma pumas activerecord])).to contain_exactly(
        /: sidekik \(did you mean sidekiq\?\)/, /: Rails \(did you mean rails\?\)/, /: nokogir \(did you mean nokogiri\?\)/
      )
    end

    it "raises on unknown severity" do
      expect {
        described_class.load(gemfile_path: "/tmp/Gemfile", severity: "critical")
      }.to raise_error(GemXray::Error, "unknown value for severity: critical (available: info, warning, danger)")
    end

    it "raises on unknown ci fail severity" do
      expect {
        described_class.load(gemfile_path: "/tmp/Gemfile", ci_fail_on: "critical")
      }.to raise_error(GemXray::Error, /unknown value for ci_fail_on: critical/)
    end
  end

  describe "#lockfile_path" do
    it "appends .lock to gemfile_path" do
      config = described_class.load(gemfile_path: "/tmp/Gemfile")
      expect(config.lockfile_path).to eq(File.expand_path("/tmp/Gemfile.lock"))
    end
  end

  describe "#project_root" do
    it "returns directory of gemfile_path" do
      config = described_class.load(gemfile_path: "/tmp/myproject/Gemfile")
      expect(config.project_root).to eq(File.expand_path("/tmp/myproject"))
    end
  end

  describe "#whitelisted?" do
    it "returns true for gems in the whitelist" do
      config = described_class.load(gemfile_path: "/tmp/Gemfile", whitelist: ["bootsnap"])
      expect(config.whitelisted?("bootsnap")).to be true
    end

    it "returns false for gems not in the whitelist" do
      config = described_class.load(gemfile_path: "/tmp/Gemfile", whitelist: ["bootsnap"])
      expect(config.whitelisted?("rails")).to be false
    end
  end

  describe "#override_for" do
    it "returns the override hash for a gem" do
      config = described_class.load(
        gemfile_path: "/tmp/Gemfile",
        overrides: { puma: { severity: "ignore" } }
      )

      expect(config.override_for(:puma)).to eq({ severity: "ignore" })
    end

    it "returns nil when no override exists" do
      config = described_class.load(gemfile_path: "/tmp/Gemfile")
      expect(config.override_for(:rails)).to be_nil
    end
  end

  describe "#ignore_gem?" do
    it "returns true when override severity is ignore" do
      config = described_class.load(
        gemfile_path: "/tmp/Gemfile",
        overrides: { puma: { severity: "ignore" } }
      )

      expect(config.ignore_gem?("puma")).to be true
    end

    it "returns false when override severity is not ignore" do
      config = described_class.load(
        gemfile_path: "/tmp/Gemfile",
        overrides: { puma: { severity: "warning" } }
      )

      expect(config.ignore_gem?("puma")).to be false
    end
  end

  describe "#override_severity_for" do
    it "returns normalized severity from override" do
      config = described_class.load(
        gemfile_path: "/tmp/Gemfile",
        overrides: { puma: { severity: "warning" } }
      )

      expect(config.override_severity_for("puma")).to eq(:warning)
    end

    it "returns nil when override severity is ignore" do
      config = described_class.load(
        gemfile_path: "/tmp/Gemfile",
        overrides: { puma: { severity: "ignore" } }
      )

      expect(config.override_severity_for("puma")).to be_nil
    end

    it "returns nil when no override" do
      config = described_class.load(gemfile_path: "/tmp/Gemfile")
      expect(config.override_severity_for("rails")).to be_nil
    end
  end

  describe "#severity_in_scope?" do
    it "returns true when result severity is within threshold" do
      config = described_class.load(gemfile_path: "/tmp/Gemfile", severity: "warning")

      expect(config.severity_in_scope?(:danger)).to be true
      expect(config.severity_in_scope?(:warning)).to be true
      expect(config.severity_in_scope?(:info)).to be false
    end
  end

  describe "#ci_failure?" do
    it "returns true when a reported result reaches the configured fail threshold" do
      config = described_class.load(gemfile_path: "/tmp/Gemfile", ci: true, ci_fail_on: "warning")
      results = [
        GemXray::Result.new(
          gem_name: "puma",
          severity: :warning,
          reasons: [GemXray::Result::Reason.new(type: :unused, detail: "unused", severity: :warning)]
        )
      ]

      expect(config.ci_failure?(results)).to be true
    end

    it "counts warnings about the run only in strict mode" do
      failure = ->(**options) { described_class.load(gemfile_path: "/tmp/Gemfile", **options).ci_failure?([], warnings: ["incomplete"]) }

      expect(failure.call(ci: true, strict: true)).to be true
      expect(failure.call(ci: true)).to be false
      expect(failure.call(strict: true)).to be false
      expect(described_class.load(gemfile_path: "/tmp/Gemfile", ci: true, strict: true).ci_failure?([])).to be false
    end

    it "returns false when ci mode is disabled" do
      config = described_class.load(gemfile_path: "/tmp/Gemfile", ci_fail_on: "danger")
      results = [
        GemXray::Result.new(
          gem_name: "puma",
          severity: :danger,
          reasons: [GemXray::Result::Reason.new(type: :unused, detail: "unused", severity: :danger)]
        )
      ]

      expect(config.ci_failure?(results)).to be false
    end
  end

  describe "#only" do
    it "normalizes comma-separated string to array of symbols" do
      config = described_class.load(
        gemfile_path: "/tmp/Gemfile",
        only: "unused,redundant"
      )

      expect(config.only).to eq(%i[unused redundant])
    end

    it "returns nil when not set" do
      config = described_class.load(gemfile_path: "/tmp/Gemfile")
      expect(config.only).to be_nil
    end
  end

  describe "#scan_dirs" do
    it "is empty because the whole project is scanned" do
      config = described_class.load(gemfile_path: "/tmp/Gemfile")
      expect(config.scan_dirs).to eq([])
    end

    it "accepts additional directories" do
      config = described_class.load(gemfile_path: "/tmp/Gemfile", scan_dirs: ["engines/billing/app"])
      expect(config.scan_dirs).to eq(["engines/billing/app"])
    end
  end

  describe "GitHub config" do
    it "has sensible defaults" do
      config = described_class.load(gemfile_path: "/tmp/Gemfile")

      expect(config.github_base_branch).to be_nil
      expect(config.github_labels).to eq(%w[dependencies cleanup])
      expect(config.github_reviewers).to eq([])
      expect(config.github_per_gem?).to be false
      expect(config.github_bundle_install?).to be true
    end
  end

  describe "license config" do
    it "has sensible defaults" do
      config = described_class.load(gemfile_path: "/tmp/Gemfile")

      expect(config.license_enabled?).to be true
      expect(config.license_allowed).to eq([])
      expect(config.license_deny_unknown?).to be false
    end

    it "can be enabled with allowed licenses" do
      config = described_class.load(
        gemfile_path: "/tmp/Gemfile",
        license: { enabled: true, allowed: %w[MIT Apache-2.0], deny_unknown: true }
      )

      expect(config.license_enabled?).to be true
      expect(config.license_allowed).to eq(%w[MIT Apache-2.0])
      expect(config.license_deny_unknown?).to be true
    end
  end

  describe "archive config" do
    it "has sensible defaults" do
      config = described_class.load(gemfile_path: "/tmp/Gemfile")

      expect(config.archive_enabled?).to be true
    end

    it "reads github token from configured env var" do
      config = described_class.load(
        gemfile_path: "/tmp/Gemfile",
        archive: { enabled: true, github_token_env: "MY_TOKEN" }
      )

      expect(config.archive_enabled?).to be true
    end
  end

  describe "analyzer selection" do
    it "lets --only replace the selection of the config file" do
      with_project(".gemxray.yml" => "only: [unused]\nexcept: [security]\n") do |dir|
        path = File.join(dir, ".gemxray.yml")

        expect(described_class.load(config_path: path)).to have_attributes(only: [:unused], except: [:security])
        expect(described_class.load(config_path: path, only: ["security"])).to have_attributes(only: [:security], except: [])
      end
    end

    it "rejects a version that it cannot compare" do
      expect(described_class.load(ruby_version: 3.4).ruby_version).to eq("3.4")
      expect { described_class.load(ruby_version: "latest") }.to raise_error(GemXray::Error, /invalid Ruby version: latest/)
      expect(described_class.load(rails_version: 8.0).rails_version).to eq("8.0")
      expect { described_class.load(rails_version: "edge") }.to raise_error(GemXray::Error, /invalid Rails version: edge/)
    end
  end

  describe "GitHub token" do
    around do |example|
      saved = ENV.to_h.slice("GITHUB_TOKEN", "GH_TOKEN")
      ENV.delete("GITHUB_TOKEN")
      ENV["GH_TOKEN"] = "from-gh"
      example.run
    ensure
      %w[GITHUB_TOKEN GH_TOKEN].each { |name| ENV[name] = saved[name] }
    end

    it "falls back to GH_TOKEN unless another variable was configured" do
      custom = described_class.load(archive: { github_token_env: "GEMXRAY_UNSET_TOKEN" })

      expect(described_class.load.archive_github_token).to eq("from-gh")
      expect(custom.archive_github_token).to be_nil

      ENV["GITHUB_TOKEN"] = ""
      expect(described_class.load.archive_github_token).to eq("from-gh")
      ENV["GH_TOKEN"] = ""
      expect(described_class.load.archive_github_token).to be_nil
    end
  end

  describe "security config" do
    it "has sensible defaults" do
      config = described_class.load(gemfile_path: "/tmp/Gemfile")

      expect(config.security_enabled?).to be true
      expect(config.security_advisory_db_path).to be_nil
      expect(config.cache_ttl).to eq(86_400)
    end

    it "can use a local advisory database path" do
      config = described_class.load(
        gemfile_path: "/tmp/Gemfile",
        security: { enabled: true, advisory_db_path: "/tmp/ruby-advisory-db" }
      )

      expect(config.security_enabled?).to be true
      expect(config.security_advisory_db_path).to eq(File.expand_path("/tmp/ruby-advisory-db"))
    end

    it "takes a relative path for one from the project, like scan_dirs" do
      path = ->(value) { described_class.load(gemfile_path: "/tmp/app/Gemfile", security: { advisory_db_path: value }).security_advisory_db_path }

      expect(path.call("../db")).to eq(File.expand_path("/tmp/db"))
      expect(path.call("~/db")).to eq(File.join(Dir.home, "db"))
      expect(path.call("")).to be_nil
    end
  end

  describe "deprecated config" do
    it "has sensible defaults" do
      config = described_class.load(gemfile_path: "/tmp/Gemfile")

      expect(config.deprecated_enabled?).to be true
      expect(config.deprecated_check_readme?).to be true
    end

    it "can disable README checks" do
      config = described_class.load(
        gemfile_path: "/tmp/Gemfile",
        deprecated: { enabled: true, check_readme: false }
      )

      expect(config.deprecated_enabled?).to be true
      expect(config.deprecated_check_readme?).to be false
    end
  end

  describe "unmaintained config" do
    it "has sensible defaults" do
      config = described_class.load(gemfile_path: "/tmp/Gemfile")

      expect(config.unmaintained_enabled?).to be true
      expect(config.unmaintained_threshold_days).to eq(730)
      expect(config.unmaintained_overrides).to eq({})
    end

    it "can set a custom inactivity threshold" do
      config = described_class.load(
        gemfile_path: "/tmp/Gemfile",
        unmaintained: { enabled: true, threshold_days: 365, github_token_env: "MY_TOKEN" }
      )

      expect(config.unmaintained_enabled?).to be true
      expect(config.unmaintained_threshold_days).to eq(365)
    end
  end

  describe "boolean flags" do
    it "treats string 'true' as truthy" do
      config = described_class.load(gemfile_path: "/tmp/Gemfile", ci: "true")
      expect(config.ci?).to be true
    end

    it "treats string 'false' as falsy" do
      config = described_class.load(gemfile_path: "/tmp/Gemfile", ci: "false")
      expect(config.ci?).to be false
    end
  end

  describe ".deep_merge" do
    it "deep merges nested hashes" do
      left = { a: { b: 1, c: 2 } }
      right = { a: { c: 3, d: 4 } }

      result = described_class.deep_merge(left, right)

      expect(result).to eq({ a: { b: 1, c: 3, d: 4 } })
    end

    it "concatenates and deduplicates arrays" do
      left = { a: [1, 2] }
      right = { a: [2, 3] }

      result = described_class.deep_merge(left, right)

      expect(result).to eq({ a: [1, 2, 3] })
    end
  end
end
