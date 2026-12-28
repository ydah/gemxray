# frozen_string_literal: true

RSpec.describe GemXray::SecurityAdvisoryFetcher do
  describe "#fetch" do
    it "loads advisories from a local ruby-advisory-db checkout" do
      with_project(
        "db/gems/rack/CVE-2020-8161.yml" => <<~YAML
          ---
          gem: rack
          cve: 2020-8161
          title: Directory traversal
          url: https://example.test/CVE-2020-8161
          patched_versions:
            - ">= 2.0.9, < 2.1.0"
            - ">= 2.1.3"
          unaffected_versions:
            - "< 2.0.0"
        YAML
      ) do |dir|
        fetcher = described_class.new(advisory_db_path: File.join(dir, "db"), cache_ttl: 0)

        advisories = fetcher.fetch("rack")

        expect(advisories.length).to eq(1)
        expect(advisories.first.identifier).to eq("CVE-2020-8161")
        expect(advisories.first.title).to eq("Directory traversal")
      end
    end

    it "tells which advisories could not be read and uses the others" do
      with_project(
        "db/gems/rack/a.yml" => "gem: rack\ncve: 2099-1\ntitle: Broken: colon\n",
        "db/gems/rack/b.yml" => "gem: rack\nghsa: aaaa-bbbb-cccc\npatched_versions:\n  - \"=> 9\"\n",
        "db/gems/rack/c.yml" => "",
        "db/gems/rack/e.yml" => "gem: rack\ncve: 2099-5\ntitle: \"\xFF\"\n",
        "db/gems/rack/d.yml" => "gem: rack\ncve: 2099-4\npatched_versions:\n  - \">= 9\"\n"
      ) do |dir|
        warnings = []
        fetcher = described_class.new(advisory_db_path: File.join(dir, "db"), warnings: warnings)

        expect(fetcher.fetch("rack").map(&:identifier)).to eq(["CVE-2099-4", "CVE-2099-5"])
        expect(warnings).to match([/\Aadvisory 2099-1 for rack could not be read/, /\Aadvisory aaaa-bbbb-cccc for rack .*=> 9/, /\Aadvisory for rack/])
      end
    end
  end

  describe "downloaded database" do
    let(:advisory) { "---\ngem: rack\nghsa: abcd-1234-efgh\npatched_versions:\n  - \">= 2.0.9\"\n" }

    def archive(files)
      buffer = StringIO.new("".b)
      Zlib::GzipWriter.wrap(buffer) do |gzip|
        Gem::Package::TarWriter.new(gzip) do |tar|
          files.each { |path, body| tar.add_file_simple(path, 0o644, body.bytesize) { |entry| entry.write(body) } }
        end
        gzip.finish
      end
      buffer.string
    end

    def with_fetchers(cache_ttl: 60)
      Dir.mktmpdir do |dir|
        yield ->(http) { described_class.new(cache_dir: dir, cache_ttl: cache_ttl, http: http) }, dir
      end
    end

    it "answers for every gem from a single download" do
      body = archive("db-master/gems/rack/GHSA-1.yml" => advisory, "db-master/rubies/ruby/CVE-1.yml" => "---\n")
      http = FakeHttp.new(described_class::ARCHIVE_URL => body)

      with_fetchers do |build|
        fetcher = build.call(http)

        expect(fetcher.fetch("rack").map(&:identifier)).to eq(["GHSA-abcd-1234-efgh"])
        expect(fetcher.fetch("rake")).to eq([])
        expect(http.requests.size).to eq(1)
        expect(build.call(FakeHttp.new).fetch("rack").size).to eq(1)
      end
    end

    it "has the advisories about Ruby, but not those about others, and replaces a copy without them" do
      files = { "db/gems/ruby/1.yml" => advisory, "db/rubies/ruby/2.yml" => "cve: 2026-2\n", "db/rubies/jruby/3.yml" => "cve: 2026-3\n" }
      http = FakeHttp.new(described_class::ARCHIVE_URL => archive(files))

      with_fetchers do |build, dir|
        File.write(File.join(dir, "ruby-advisory-db.json"), JSON.generate("rack" => []))

        expect(build.call(http).fetch(described_class::RUBY).map(&:cve)).to eq(["2026-2"])
        expect(build.call(FakeHttp.new).fetch(described_class::RUBY).size).to eq(1)
        expect(build.call(FakeHttp.new).fetch("ruby").size).to eq(1)
      end
    end

    it "falls back to an expired copy when the download fails" do
      http = FakeHttp.new(described_class::ARCHIVE_URL => archive("db/gems/rack/1.yml" => advisory))

      with_fetchers do |build, dir|
        build.call(http).fetch("rack")
        File.utime(Time.at(0), Time.at(0), *Dir[File.join(dir, "*.json")])

        fetcher = build.call(FakeHttp.new)
        expect(fetcher.fetch("rack").size).to eq(1)
        expect(fetcher.send(:warnings)).to eq(["ruby-advisory-db could not be updated, so vulnerabilities published since #{Time.at(0).strftime('%Y-%m-%d')} may be missing"])
      end
    end

    it "asks for new advisories after an hour, and downloads them only when there are any" do
      old = FakeHttp.new(described_class::ARCHIVE_URL => archive("db/gems/rack/1.yml" => advisory))
      new = FakeHttp.new(described_class::ARCHIVE_URL => archive("db/gems/rack/1.yml" => advisory, "db/gems/rack/2.yml" => advisory))

      with_fetchers(cache_ttl: 86_400) do |build, dir|
        age = ->(seconds) { File.utime(Time.now - seconds, Time.now - seconds, *Dir[File.join(dir, "*.json")]) }
        expect(build.call(old).fetch("rack").size).to eq(1)

        age.call(3000)
        expect(build.call(new).fetch("rack").size).to eq(1)

        age.call(4000)
        expect(build.call(old).fetch("rack").size).to eq(1)
        expect(old.requests.size).to eq(1)
        expect(build.call(new).fetch("rack").size).to eq(1)

        age.call(4000)
        expect(build.call(new).fetch("rack").size).to eq(2)
      end
    end

    it "does not use a copy without a cache" do
      with_fetchers(cache_ttl: 0) do |build, dir|
        File.write(File.join(dir, "ruby-advisory-db.json"), JSON.generate("rack" => [advisory], described_class::RUBY => []))

        expect { build.call(FakeHttp.new).fetch("rack") }.to raise_error(described_class::UnavailableError)
      end
    end

    it "raises rather than claiming that nothing is vulnerable" do
      with_fetchers do |build|
        expect { build.call(FakeHttp.new).fetch("rack") }
          .to raise_error(described_class::UnavailableError, /no vulnerabilities were checked/)
        broken = FakeHttp.new(described_class::ARCHIVE_URL => "not a gzip file")
        expect { build.call(broken).fetch("rack") }.to raise_error(described_class::UnavailableError)
      end
    end

    it "rejects a local path that is not an advisory database" do
      expect { described_class.new(advisory_db_path: "/nonexistent").fetch("rack") }
        .to raise_error(GemXray::Error, /no ruby-advisory-db checkout/)
    end
  end

  describe GemXray::SecurityAdvisoryFetcher::Advisory do
    it "treats patched versions as safe and affected versions as vulnerable" do
      advisory = described_class.new(
        gem_name: "rack",
        cve: "2020-8161",
        patched_versions: [">= 2.0.9, < 2.1.0", ">= 2.1.3"],
        unaffected_versions: ["< 2.0.0"]
      )

      expect(advisory.vulnerable?("2.0.8")).to be true
      expect(advisory.vulnerable?("2.0.9")).to be false
      expect(advisory.vulnerable?("2.1.2")).to be true
      expect(advisory.vulnerable?("2.1.3")).to be false
      expect(advisory.vulnerable?("1.6.13")).to be false
    end

    it "rates the score" do
      text = ->(cvss) { described_class.new(title: "Leak", patched_versions: [], unaffected_versions: [], cvss: cvss).cvss_text }

      expect([10.0, 9.0, 8.9, 7.0, 6.9, 4.0, 3.9, nil].map(&text))
        .to eq(["CVSS 10.0 critical", "CVSS 9.0 critical", "CVSS 8.9 high", "CVSS 7.0 high", "CVSS 6.9 medium", "CVSS 4.0 medium", "CVSS 3.9 low", nil])
    end

    it "normalizes CVE identifiers" do
      advisory = described_class.new(
        gem_name: "rack",
        cve: "2020-8161",
        patched_versions: [],
        unaffected_versions: []
      )

      expect(advisory.identifier).to eq("CVE-2020-8161")
    end

    it "uses the best identifier that there is" do
      identifier = ->(**ids) { described_class.new(title: "Leak", patched_versions: [], unaffected_versions: [], **ids).identifier }

      expect(identifier.call(cve: "2020-1", ghsa: "abcd", osvdb: 1)).to eq("CVE-2020-1")
      expect(identifier.call(ghsa: "abcd", osvdb: 1)).to eq("GHSA-abcd")
      expect(identifier.call(id: "X-1", osvdb: 1)).to eq("X-1")
      expect(identifier.call(osvdb: 1)).to eq("OSVDB-1")
      expect(identifier.call).to eq("Leak")
    end
  end
end
