# frozen_string_literal: true

require "rubygems/package"
require "stringio"
require "uri"

RSpec.describe GemXray::GemMetadataResolver do
  it "finds what the last file of a large gem requires" do
    stub_installed_gems("large" => (1..described_class::MAX_FILES).to_h { |number| [format("large/a%03d.rb", number), ""] }.merge("large/z.rb" => %(require "csv"\n)))

    expect(described_class.new.requires_of("large")).to eq(["csv"])
  end

  it "finds what an extension in C requires" do
    stub_installed_gems("store" => { "store.rb" => "", "../ext/store.c" => %(  rb_require("bigdecimal");\n  // rb_require("csv");\n), "../ext/store/more.c" => %(  rb_require("date");\n) })

    expect(described_class.new.native_requires_of("store")).to contain_exactly("bigdecimal", "date")
  end

  it "extracts constant candidates and detects railties from installed gem files" do
    Dir.mktmpdir("gem-metadata") do |dir|
      lib_dir = File.join(dir, "lib")
      FileUtils.mkdir_p(lib_dir)
      File.write(File.join(lib_dir, "fancy_thing.rb"), "module FancyThing\n  class Engine < Rails::Engine; end\nend\n")

      spec = Struct.new(:full_gem_path, :require_paths, :executables, :version)
                   .new(dir, ["lib"], [], Gem::Version.new("1.0.0"))

      allow(Gem::Specification).to receive(:find_all_by_name).with("fancy_thing").and_return([spec])

      resolver = described_class.new

      expect(resolver.constant_candidates_for("fancy_thing")).to include("FancyThing")
      expect(resolver.railtie?("fancy_thing")).to eq(true)
    end
  end

  it "reads gems with a C extension, which also have an absolute load path" do
    stub_installed_gems("native" => { "native.rb" => "module Native\nend\n" })
    spec = Gem::Specification.find_all_by_name("native").first
    compiled = File.join(spec.full_gem_path, "compiled")
    FileUtils.mkdir_p(compiled)
    File.write(File.join(compiled, "native_config.rb"), "module NativeConfig\nend\n")
    allow(spec).to receive(:require_paths).and_return([compiled, "lib"])
    allow(Gem::Specification).to receive(:find_all_by_name).with("native").and_return([spec])

    expect(described_class.new.require_paths_for("native")).to contain_exactly("native", "native_config")
  end

  it "reads the code of a gem again only after it changed" do
    stub_installed_gems("fancy" => { "fancy.rb" => "module Fancy\nend\n" })
    path = File.join(Gem::Specification.find_all_by_name("fancy").first.full_gem_path, "lib", "fancy.rb")
    reads = 0
    inspect_gem = lambda do
      resolver = described_class.new
      allow(resolver).to receive(:read_source).and_wrap_original { |original, file| (reads += 1) && original.call(file) }
      [resolver.constant_candidates_for("fancy"), resolver.require_paths_for("fancy"), resolver.railtie?("fancy")]
    end

    expect(Array.new(2) { inspect_gem.call }).to all(eq([["Fancy"], ["fancy"], false]))
    expect(reads).to eq(1)

    File.write(path, "module Fancy\n  class Engine < Rails::Engine; end\nend\n")
    expect(inspect_gem.call.last).to be(true)

    spec = Gem::Specification.find_all_by_name("fancy").first
    spec.executables = ["fancy-cli"]
    allow(Gem::Specification).to receive(:find_all_by_name).and_return([spec])
    expect(described_class.new.executables_for("fancy")).to eq(["fancy-cli"])

    Dir[File.join(Dir.home, ".gemxray", "cache", "gem_metadata", "profiles", "*")].each { |file| File.write(file, "{") }
    expect(inspect_gem.call.last).to be(true)
  end

  it "only checks whether RubyGems installed a gem again" do
    Dir.mktmpdir("gems") do |dir|
      code = File.join(dir, "gems/fancy-1.0.0/lib/fancy.rb")
      gemspec = File.join(dir, "specifications/fancy-1.0.0.gemspec")
      [code, gemspec].each { |path| FileUtils.mkdir_p(File.dirname(path)) }
      install = lambda do |content, time|
        File.write(code, content)
        File.write(gemspec, "")
        File.utime(time, time, gemspec)
      end
      spec = Gem::Specification.new("fancy", "1.0.0") { |config| config.loaded_from = gemspec }
      allow(Gem::Specification).to receive(:find_all_by_name).and_return([spec])

      install.call("module Fancy\nend\n", Time.at(1_000_000_000))
      expect(described_class.new.constant_candidates_for("fancy")).to eq(["Fancy"])
      expect(Dir).not_to receive(:glob).with("**/*.rb", anything)
      expect(described_class.new.constant_candidates_for("fancy")).to eq(["Fancy"])
      RSpec::Mocks.space.proxy_for(Dir).reset
      install.call("module Other\nend\n", Time.at(1_000_000_100))
      expect(described_class.new.constant_candidates_for("fancy")).to include("Other")
    end
  end

  it "inspects a gem from GitHub that is not installed" do
    Dir.mktmpdir("github") do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "lib", "forked.rb"), "module SurprisingName\nend\n")
      package = GemXray::GithubSource::Package.new(full_gem_path: dir, require_paths: ["lib"], executables: ["forked-cli"])
      allow_any_instance_of(GemXray::GithubSource).to receive(:package).with("forked", "example/forked", "abc").and_return(package)
      resolver = described_class.new(unpublished: ["forked"], github_revisions: { "forked" => %w[example/forked abc] })

      expect(resolver.constant_candidates_for("forked")).to include("SurprisingName")
      expect(resolver.executables_for("forked")).to eq(["forked-cli"])
    end
  end

  it "tells when GitHub cannot be reached" do
    offline = described_class.new(unpublished: ["other"], github_revisions: { "other" => ["example/other", "a" * 40] })
    expect(offline.usage_blind_spot("other")).to include("could not be inspected")
    expect(offline.warnings).to contain_exactly(include("1 gem could not be downloaded", "other"))
  end

  it "falls back to a remote gem package when the gem is not installed locally" do
    Dir.mktmpdir("gem-metadata") do |dir|
      gem_path, spec = build_remote_gem(dir, "fancy_remote", "1.2.3")
      source = instance_double("GemSource", uri: URI("https://rubygems.org/"))
      spec_fetcher = instance_double(Gem::SpecFetcher)
      remote_fetcher = instance_double(Gem::RemoteFetcher, download: gem_path)

      allow(spec_fetcher).to receive(:spec_for_dependency) do |dependency|
        expect(dependency.name).to eq("fancy_remote")
        expect(dependency.requirement.to_s).to eq("~> 1.2")
        [[[spec, source]], []]
      end
      allow(Gem::Specification).to receive(:find_all_by_name).with("fancy_remote").and_return([])

      resolver = described_class.new(
        cache_dir: File.join(dir, "cache"),
        spec_fetcher: spec_fetcher,
        remote_fetcher: remote_fetcher
      )

      expect(resolver.constant_candidates_for("fancy_remote", version_requirement: "~> 1.2")).to include("FancyRemote")
      expect(resolver.railtie?("fancy_remote", version_requirement: "~> 1.2")).to eq(true)
    end
  end

  it "does not search the remote index for gems that are not published there" do
    spec_fetcher = instance_double(Gem::SpecFetcher)
    resolver = described_class.new(spec_fetcher: spec_fetcher, unpublished: ["internal"])

    expect(resolver.usage_blind_spot("internal", version_requirement: "1.0.0")).to include("could not be inspected")
  end

  it "reuses an unpacked package of the locked version without asking the remote index" do
    Dir.mktmpdir("gem-metadata") do |dir|
      gem_path, spec = build_remote_gem(dir, "fancy_remote", "1.2.3")
      source = instance_double("GemSource", uri: URI("https://rubygems.org/"))
      online = instance_double(Gem::SpecFetcher, spec_for_dependency: [[[spec, source]], []])
      offline = instance_double(Gem::SpecFetcher)
      remote_fetcher = instance_double(Gem::RemoteFetcher, download: gem_path)
      build = lambda do |spec_fetcher|
        described_class.new(cache_dir: File.join(dir, "cache"), spec_fetcher: spec_fetcher, remote_fetcher: remote_fetcher)
      end

      build.call(online).railtie?("fancy_remote", version_requirement: "1.2.3")

      expect(build.call(offline).railtie?("fancy_remote", version_requirement: "1.2.3")).to be(true)
    end
  end

  it "finds the newest package that it has already unpacked if nobody may ask for the gem and its version is unknown" do
    Dir.mktmpdir("gem-metadata") do |dir|
      %w[1.9.0 1.10.0].each do |version|
        gem_path, = build_remote_gem(dir, "fancy_remote", version, extension: { "lib/v#{version.delete('.')}.rb" => "" })
        described_class.new(cache_dir: "#{dir}/cache", remote_fetcher: instance_double(Gem::RemoteFetcher, download: gem_path))
                       .require_paths_for("fancy_remote", version_requirement: version)
      end
      FileUtils.cp_r("#{dir}/cache/extracted/fancy_remote-1.10.0", "#{dir}/cache/extracted/fancy_remote-2fa-3.0.0")
      resolver = described_class.new(cache_dir: "#{dir}/cache", spec_fetcher: instance_double(Gem::SpecFetcher), unpublished: %w[fancy_remote other])

      expect(resolver.require_paths_for("fancy_remote")).to contain_exactly("fancy_remote", "v1100")
      expect(resolver.require_paths_for("fancy_remote", version_requirement: "2.0.0")).to eq([])
      expect(resolver.require_paths_for("other")).to eq([])
    end
  end

  it "downloads a locked version without asking the index" do
    Dir.mktmpdir("gem-metadata") do |dir|
      gem_path, = build_remote_gem(dir, "fancy_remote", "1.2.3")
      remote_fetcher = instance_double(Gem::RemoteFetcher)
      allow(remote_fetcher).to receive(:download) do |spec, _uri, _dir|
        expect(spec.full_name).to eq("fancy_remote-1.2.3")
        gem_path
      end
      resolver = described_class.new(
        cache_dir: File.join(dir, "cache"), spec_fetcher: instance_double(Gem::SpecFetcher), remote_fetcher: remote_fetcher
      )

      expect(resolver.require_paths_for("fancy_remote", version_requirement: "1.2.3")).to eq(["fancy_remote"])
    end
  end

  it "reads the package of a gem whose code is not in its own directory, also with a slash after the require path" do
    Dir.mktmpdir("gem-metadata") do |dir|
      gem_path, spec = build_remote_gem(dir, "fancy_remote", "1.2.3", require_path: "lib/")
      allow(spec).to receive(:full_gem_path).and_return(File.join(dir, "empty"))
      allow(Gem::Specification).to receive(:find_all_by_name).with("fancy_remote").and_return([spec])
      resolver = described_class.new(
        cache_dir: File.join(dir, "cache"), spec_fetcher: instance_double(Gem::SpecFetcher),
        remote_fetcher: instance_double(Gem::RemoteFetcher, download: gem_path)
      )

      expect(resolver.require_paths_for("fancy_remote", version_requirement: "1.2.3")).to eq(["fancy_remote"])
    end
  end

  it "does not download an installed gem that has no Ruby code" do
    Dir.mktmpdir("gems") do |dir|
      spec = Gem::Specification.new("tool-static", "1.0.0") do |config|
        config.loaded_from = File.join(dir, "specifications/tool-static-1.0.0.gemspec")
        config.executables = ["tool"]
      end
      FileUtils.mkdir_p([File.dirname(spec.loaded_from), File.join(spec.full_gem_path, "libexec")])
      File.write(spec.loaded_from, "")
      allow(Gem::Specification).to receive(:find_all_by_name).with("tool-static").and_return([spec])
      resolver = described_class.new(cache_dir: File.join(dir, "cache"), http: http = FakeHttp.new)

      expect(resolver.usage_blind_spot("tool-static")).to eq("the gem contains no Ruby code")
      expect(resolver.executables_for("tool-static")).to eq(["tool"])
      expect(http.requests).to be_empty
    end
  end

  it "inspects many installed gems in several processes" do
    skip "needs fork" unless Process.respond_to?(:fork)
    names = (1..25).map { |number| "fancy_#{number}" }
    stub_installed_gems(names.to_h { |name| [name, { "#{name}.rb" => "module #{name.capitalize.delete('_')}\nend\n" }] })
    allow(Etc).to receive(:nprocessors).and_return(4)
    cache_dir = Dir.mktmpdir("gem-metadata", SPEC_HOME)
    resolver = described_class.new(cache_dir: cache_dir)
    allow(resolver).to receive(:build_profile).and_wrap_original { |original, source| source.name == "fancy_3" ? raise("broken") : original.call(source) }
    allow(resolver).to receive(:fork).and_wrap_original { |original, &block| original.call(&block) }

    resolver.inspect_installed(names.to_h { |name| [name, "1.0.0"] })
    expect(resolver).to have_received(:fork).twice
    # A process stops at a gem that it cannot inspect. The others are in the cache.
    profiles = Dir.children(File.join(cache_dir, "profiles"))
    expect(profiles).to include(*names.each_with_index.reject { |_name, index| index.even? }.map { |name, _index| "#{name}.json" })

    other = described_class.new(cache_dir: cache_dir)
    allow(other).to receive(:inspect_files).and_wrap_original { |original, *arguments| original.call(*arguments) }
    expect(names.flat_map { |name| other.constant_candidates_for(name) }).to include("Fancy1", "Fancy3", "Fancy25")
    expect(other).to have_received(:inspect_files).exactly(12).times

    # There is nothing to do the next time.
    expect(other).not_to receive(:fork)
    other.inspect_installed(names.to_h { |name| [name, "1.0.0"] })
  end

  it "looks up the newest matching version of a single gem and reuses its package" do
    Dir.mktmpdir("gem-metadata") do |dir|
      gem_path, = build_remote_gem(dir, "fancy_remote", "1.2.3")
      versions = "---\n1.2.2 |checksum:a\n1.2.3 |checksum:b\n1.2.4-java |checksum:d\n1.3.0.rc1 |checksum:e\n2.0.0 |checksum:c\n"
      http = FakeHttp.new("https://index.rubygems.org/info/fancy_remote" => versions)
      remote_fetcher = instance_double(Gem::RemoteFetcher)
      allow(remote_fetcher).to receive(:download) do |spec, _uri, _dir|
        expect(spec.full_name).to eq("fancy_remote-1.2.3")
        gem_path
      end

      2.times do
        resolver = described_class.new(cache_dir: File.join(dir, "cache"), remote_fetcher: remote_fetcher, http: http)
        expect(resolver.railtie?("fancy_remote", version_requirement: "~> 1.2")).to be(true)
      end
      expect(remote_fetcher).to have_received(:download).once
    end
  end

  it "downloads several gems at the same time, each over a connection of its own" do
    Dir.mktmpdir("gem-metadata") do |dir|
      paths = %w[gem_a gem_b].to_h { |name| [name, build_remote_gem(dir, name, "1.0.0").first] }
      started = Queue.new
      allow(Gem::RemoteFetcher).to receive(:new) do
        instance_double(Gem::RemoteFetcher).tap do |fetcher|
          allow(fetcher).to receive(:download) do |spec, *|
            started << spec.name
            sleep 0.01 until started.size == 2
            paths.fetch(spec.name)
          end
        end
      end
      resolver = described_class.new(cache_dir: File.join(dir, "cache"))

      found = Timeout.timeout(5) { paths.keys.map { |name| Thread.new { resolver.require_paths_for(name, version_requirement: "1.0.0") } }.map(&:value) }
      expect(found).to eq([["gem_a"], ["gem_b"]])
      expect(Gem::RemoteFetcher).to have_received(:new).twice
    end
  end

  it "downloads a gem once when several threads ask for it" do
    Dir.mktmpdir("gem-metadata") do |dir|
      gem_path, = build_remote_gem(dir, "fancy_remote", "1.2.3")
      remote_fetcher = instance_double(Gem::RemoteFetcher)
      allow(remote_fetcher).to receive(:download) do
        sleep 0.05
        gem_path
      end
      resolver = described_class.new(cache_dir: File.join(dir, "cache"), remote_fetcher: remote_fetcher)

      threads = Array.new(4) { Thread.new { resolver.railtie?("fancy_remote", version_requirement: "1.2.3") } }

      expect(threads.map(&:value)).to all(be(true))
      expect(remote_fetcher).to have_received(:download).once
    end
  end

  it "stops after repeated failures and names the gems it could not inspect" do
    resolver = described_class.new

    %w[a b c d e].each { |name| resolver.railtie?(name, version_requirement: "1.0") }

    expect(resolver.warnings).to contain_exactly(include("5 gems could not be downloaded", "a, b, c, d, e"))
    expect(Gem::SpecFetcher.fetcher).to have_received(:spec_for_dependency).exactly(3).times
  end

  it "keeps looking up other gems after one has no package for this platform" do
    mismatch = Gem::PlatformMismatch.new("native_only", Gem::Version.new("1.0.0"))
    spec_fetcher = instance_double(Gem::SpecFetcher, spec_for_dependency: [[], [mismatch]])
    resolver = described_class.new(spec_fetcher: spec_fetcher, remote_fetcher: instance_double(Gem::RemoteFetcher))

    resolver.constant_candidates_for("native_only")
    resolver.constant_candidates_for("another_missing_gem")

    expect(spec_fetcher).to have_received(:spec_for_dependency).twice
  end

  it "qualifies constants and leaves out namespaces that Ruby or Rails owns" do
    stub_installed_gems(
      "json-tool" => {
        "json-tool.rb" => %(require "json/tool"\n),
        "json/tool.rb" => "module JSON\n  class Tool\n    class Error < StandardError; end\n  end\nend\n"
      }
    )
    resolver = described_class.new

    constants = resolver.constant_candidates_for("json-tool")

    expect(constants).to include("JSON::Tool", "JSON::Tool::Error")
    expect(constants).not_to include("JSON", "Error")
    expect(resolver.require_paths_for("json-tool")).to contain_exactly("json-tool", "json/tool")
    expect(resolver.usage_blind_spot("json-tool")).to be_nil
  end

  it "explains when missing references prove nothing" do
    stub_installed_gems(
      "native_patch" => { "native_patch.rb" => %(require "native_patch/native_patch"\n) },
      "grouping" => { "grouping.rb" => "module Grouping\nend\nmodule Enumerable\n  def group_nicely; end\nend\n" },
      "headline" => { "headline.rb" => "class String\n  def headline; end\nend\nif defined?(Host)\n  module Host::Inflector\n  end\nend\n" },
      "hooked" => { "hooked.rb" => "module Hooked\nend\nActiveSupport.on_load(:active_record) { extend Hooked }\n" },
      "login" => { "login.rb" => %(class Login\nend\nNet::IMAP.add_authenticator("LOGIN2", Login)\n) },
      "tracker" => { "tracker.rb" => "class Tracker\nend\nHost::Registry.add_issue_tracker(Tracker)\n" },
      "tool_vendored" => { "tool_vendored.rb" => "module ToolVendored\nend\nTool.command = '/bin/tool'\n" },
      "form_errors" => { "form_errors.rb" => "class ActionView::Base\n  include Messages\nend\n" },
      "isbn" => { "isbn.rb" => "module Isbn\n  class IsbnFormatValidator < ActiveModel::EachValidator\n  end\nend\n" },
      "helpers" => { "helpers.rb" => "module Extra\nend\nHost::Helpers.send(:include, Extra)\n" },
      "deadlock_retry" => { "deadlock_retry.rb" => "module DeadlockRetry\nend\nActiveRecord::Base.singleton_class.prepend(DeadlockRetry)\n" },
      "defaults" => { "defaults.rb" => "module Defaults\nend\nclass << ActiveRecord::Base\n  def defaults; end\nend\n" },
      "printer" => { "printer.rb" => "class Printer\nend\ndef tp(data); end\n" },
      "drawing" => { "drawing.rb" => "class Drawing\nend\nHost::Document.extensions << Drawing\n" },
      "comments" => { "comments.rb" => "module Comments\nend\nar_class = 'ActiveRecord::Base'.constantize\nar_class.prepend Comments\n" },
      "registry" => { "registry.rb" => "NAMES = []\nI18n.load_path << 'en.yml'\nNAMES.include?(1)\nNAMES.register(1)\npath.prepend('/')\n# Host.include(Registry)\nRegistry.include(Enumerable)\nProcess.singleton_class.prepend(Fork)\nclass Registry\nend\ndef self.registry; end\nRegistry.register(:default)\nRegistry.size = 1\n# Other.size = 1\nRack::Mime == 1\n" }
    )
    resolver = described_class.new

    extensions = %w[native_patch grouping headline hooked login tracker tool_vendored form_errors isbn helpers deadlock_retry defaults printer comments drawing]
    expect(extensions.reject { |name| resolver.usage_blind_spot(name).to_s.include?("extends other code") }).to eq([])
    expect(resolver.usage_blind_spot("registry")).to be_nil
    expect(resolver.usage_blind_spot("private_gem")).to include("could not be inspected")
  end

  it "doubts that a gem with a command is unused, because someone may run it by hand" do
    stub_installed_gems({ "server" => { "server.rb" => "class Server\nend\n" } }, ["serve"])

    expect(described_class.new.usage_blind_spot("server")).to eq("someone may run its command serve by hand")
    stub_installed_gems({ "native_patch" => { "native_patch.rb" => "class String\n  def patch; end\nend\n" } }, ["patch"])
    expect(described_class.new.usage_blind_spot("native_patch"))
      .to eq("the gem extends other code, which a scan cannot trace, and someone may run its command patch by hand")
    stub_installed_gems("gem-bump" => { "bump.rb" => "class Bump\nend\n", "rubygems_plugin.rb" => "require 'bump'\n" })
    expect(described_class.new.usage_blind_spot("gem-bump")).to eq("it extends the command gem, which someone may run by hand")
  end

  it "finds what the extension of a downloaded gem requires, and remembers it" do
    Dir.mktmpdir do |dir|
      code = { "ext/store.c" => %(\trb_require("bigdecimal");\n), "ext/store/store.c" => %(  rb_require("date");\n), "ext/store/vendor/other.c" => %(  rb_require("csv");\n) }
      gem_path, spec = build_remote_gem(dir, "remote_store", "1.2.3", extension: code)
      fetcher = instance_double(Gem::RemoteFetcher)
      allow(fetcher).to receive(:download).once { gem_path }
      resolver = -> { described_class.new(cache_dir: File.join(dir, "cache"), remote_fetcher: fetcher, http: instance_double(GemXray::HttpClient, reachable?: true)) }

      2.times { expect(resolver.call.native_requires_of(spec.name, version_requirement: "1.2.3")).to contain_exactly("bigdecimal", "date") }
    end
  end

  def build_remote_gem(dir, name, version, require_path: "lib", extension: {})
    lib_dir = File.join(dir, "build", "lib")
    FileUtils.mkdir_p(lib_dir)
    File.write(
      File.join(lib_dir, "#{name}.rb"),
      "module FancyRemote\n  class Engine < Rails::Engine; end\nend\n"
    )

    extension.each do |path, code|
      FileUtils.mkdir_p(File.dirname(File.join(dir, "build", path)))
      File.write(File.join(dir, "build", path), code)
    end

    spec = Gem::Specification.new do |gem_spec|
      gem_spec.name = name
      gem_spec.version = version
      gem_spec.summary = "test gem"
      gem_spec.author = "gemxray"
      gem_spec.files = ["lib/#{name}.rb", *extension.keys]
      gem_spec.extensions = extension.keys.first(1)
      gem_spec.require_paths = [require_path]
    end

    gem_path = nil
    original_stdout = $stdout
    $stdout = StringIO.new
    Dir.chdir(File.join(dir, "build")) do
      gem_path = File.join(Dir.pwd, Gem::Package.build(spec, true))
    end
    $stdout = original_stdout

    [gem_path, spec]
  ensure
    $stdout = original_stdout if defined?(original_stdout) && original_stdout
  end
end
