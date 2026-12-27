# frozen_string_literal: true

RSpec.describe GemXray::Cache do
  let(:now) { Time.now }

  def with_cache(entries)
    Dir.mktmpdir do |dir|
      entries.each do |path, days|
        FileUtils.mkdir_p(File.join(dir, path))
        File.write(File.join(dir, path, "file"), "")
        File.utime(now, now - (days * 86_400), File.join(dir, path))
      end
      yield dir, -> { entries.keys.select { |path| File.exist?(File.join(dir, path)) } }
    end
  end

  it "removes what was not used for a month, once a day" do
    with_cache("http/old" => 31, "http/new" => 29, "gem_metadata/extracted/rack-1.0" => 40, "security/data" => 90) do |dir, kept|
      described_class.clean(directory: dir, now: now)
      expect(kept.call).to eq(%w[http/new security/data])

      File.utime(now, now - (31 * 86_400), File.join(dir, "http/new"))
      described_class.clean(directory: dir, now: now)
      expect(kept.call).to include("http/new")
      described_class.clean(directory: dir, now: now + 86_401)
      expect(kept.call).to eq(%w[security/data])
    end
  end

  it "keeps what is used" do
    with_cache("gem_metadata/github/a" => 40) do |dir, kept|
      described_class.used(File.join(dir, "gem_metadata/github/a"))
      described_class.clean(directory: dir, now: now)

      expect(kept.call).to eq(%w[gem_metadata/github/a])
    end
  end

  it "ignores links, missing directories, and what it may not change" do
    with_cache("outside" => 40, "http" => 0) do |dir, kept|
      File.symlink(File.join(dir, "outside"), File.join(dir, "http/link"))
      described_class.clean(directory: dir, now: now + (40 * 86_400))

      expect(kept.call).to eq(%w[outside http])
      expect(File).to exist(File.join(dir, "outside/file"))
      expect(File).not_to be_symlink(File.join(dir, "http/link"))
      expect { described_class.clean(directory: File.join(dir, "none")) }.not_to raise_error
      expect { described_class.used(File.join(dir, "none")) }.not_to raise_error
      recent = File.join(dir, "outside/file")
      File.utime(Time.now - 60, Time.now - 60, recent)
      expect { described_class.used(recent) }.not_to(change { File.mtime(recent) })
    end
  end

  it "uses a temporary directory when the home directory cannot be written to" do
    home = Dir.home
    expect(described_class.directory("http")).to eq(File.join(home, ".gemxray", "cache", "http"))

    with_project("home" => "a file") do |dir|
      ENV["HOME"] = File.join(dir, "home")
      directory = described_class.directory("http")
      expect(directory).not_to start_with(dir)
      expect(File.writable?(File.dirname(directory))).to be(true)
      expect(described_class.directory("licenses")).to eq(File.join(File.dirname(directory), "licenses"))

      allow(Dir).to receive(:mktmpdir).and_raise(ArgumentError)
      described_class.instance_variable_set(:@temporary, nil)
      expect(described_class.directory("http")).to eq(File.join(dir, "home", ".gemxray", "cache", "http"))
    ensure
      ENV["HOME"] = home
    end
  end
end
