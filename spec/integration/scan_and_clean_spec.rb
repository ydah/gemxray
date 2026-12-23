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
      readme_deprecated: false,
      readme_url: nil,
      source: :unknown
    )
    deprecated_fetcher = instance_double(GemXray::DeprecatedGemFetcher, fetch: deprecated_info)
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
end
