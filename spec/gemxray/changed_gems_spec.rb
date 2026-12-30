# frozen_string_literal: true

require "open3"

RSpec.describe GemXray::ChangedGems do
  def git(dir, *arguments)
    output, status = Open3.capture2e("git", "-c", "user.name=Test", "-c", "user.email=test@example.test", *arguments, chdir: dir)
    raise output unless status.success?
  end

  def commit(dir, files)
    files.each { |name, content| File.write(File.join(dir, name), content) }
    git(dir, "add", "-A")
    git(dir, "commit", "-m", "Change")
  end

  def lockfile(*names)
    "GEM\n  remote: https://rubygems.org/\n  specs:\n#{names.map { |name| "    #{name} (1.0)\n" }.join}\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n"
  end

  def changed_since(dir, revision)
    described_class.new(build_config(dir), revision)
  end

  it "finds gems that were added, removed, or declared differently on this branch" do
    with_project("Gemfile" => <<~RUBY, "Gemfile.lock" => lockfile("same", "old", "needed")) do |dir|
      gem "same"
      gem "old"
      gem "moved"
      gem "pinned", "~> 1.0"
    RUBY
      git(dir, "init", "-b", "main")
      commit(dir, {})
      git(dir, "switch", "-c", "feature")
      commit(dir, "Gemfile" => <<~RUBY, "Gemfile.lock" => lockfile("same", "added", "helper"))
        gem   "same" # a comment
        gem "added"
        group :test do
          gem "moved"
        end
        gem "pinned", "~> 2.0"
      RUBY
      git(dir, "switch", "main")
      commit(dir, "Gemfile" => %(gem "by_others"\n))
      git(dir, "switch", "feature")

      expect(changed_since(dir, "main").names).to contain_exactly("old", "needed", "added", "helper", "moved", "pinned")
      expect(changed_since(dir, "HEAD").names).to be_empty
      File.write(File.join(dir, "Gemfile"), %(gem "uncommitted"\n), mode: "a")
      expect(changed_since(dir, "HEAD").names).to eq(["uncommitted"])
    end
  end

  it "finds changes around the lines of the gems" do
    before = "v = '1.0'\ngem 'a'\ngem 'b', v\ngem 'c'\ngem 'same'\n%w[d e].each { |name| gem name }\n"
    after = <<~RUBY
      v = '2.0'
      group(:test) { gem 'a' }
      gem 'b', v
      source('https://gems.example.test') do # ours
        gem 'c'
      end
      gem 'same'
      %w[d f].each { |name| gem name }
    RUBY
    with_project("Gemfile" => before) do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, {})
      commit(dir, "Gemfile" => after)

      expect(changed_since(dir, "HEAD^1").names).to contain_exactly("a", "b", "c", "e", "f")
    end
  end

  it "finds changes to an evaluated file that affect gems elsewhere" do
    with_project("Gemfile" => "eval_gemfile 'versions.rb'\ngem 'a', @a\ngem 'b'\n", "versions.rb" => "@a = '1.0'\ngem 'c'\n") do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, {})
      commit(dir, "versions.rb" => "@a = '2.0'\ngem 'c'\n")

      expect(changed_since(dir, "HEAD^1").names).to eq(["a"])
    end
  end

  it "compares the lines when an earlier Gemfile cannot be evaluated" do
    with_project("Gemfile" => "unknown_method\ngem 'a'\n") do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, {})
      commit(dir, "Gemfile" => "gem 'a'\ngem 'b'\n")

      expect(changed_since(dir, "HEAD^1").names).to eq(["b"])
      commit(dir, "Gemfile" => "gem 'a', '2'\ngem 'b'\n")
      expect(changed_since(dir, "HEAD~2").names).to eq(%w[a b])
    end
  end

  it "ignores updates to another version" do
    with_project("Gemfile" => %(gem "same"\n), "Gemfile.lock" => lockfile("same")) do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, {})
      commit(dir, "Gemfile.lock" => lockfile("same").sub("1.0", "2.0"))

      expect(changed_since(dir, "HEAD^1").names).to be_empty
    end
  end

  it "finds dependencies that a gemspec adds or removes" do
    with_project("Gemfile" => "gemspec\n", "own.gemspec" => %(Gem::Specification.new { |s| s.name = "own"; s.add_dependency "same"; s.add_dependency "old" }\n)) do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, {})
      gemspec = %(Gem::Specification.new do |s|\n  s.name = "own"\n  s.add_dependency "same"\n  s.add_development_dependency "added"\nend\n)
      File.write(File.join(dir, "own.gemspec"), gemspec)

      expect(changed_since(dir, "HEAD").names).to contain_exactly("old", "added")
    end

    gemspec = %(Gem::Specification.new { |s| s.name = "own"; s.version = "1.0.0"; s.add_dependency "same" }\n)
    lock = "PATH\n  remote: core\n  specs:\n    own (1.0.0)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  own!\n"
    with_project("Gemfile" => %(gemspec path: "core"\n), "Gemfile.lock" => lock, "core/own.gemspec" => gemspec) do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, {})
      File.write(File.join(dir, "core/own.gemspec"), gemspec.sub("same", "new"))

      expect(changed_since(dir, "HEAD").names).to contain_exactly("same", "new")
    end
  end

  it "does not take files outside of the repository for changed" do
    gemspec = %(Gem::Specification.new { |s| s.name = "own"; s.version = "1.0.0"; s.add_dependency "alpha" }\n)
    files = { "app/Gemfile" => %(gemspec path: "../own"\neval_gemfile "../shared.rb"\n), "own/own.gemspec" => gemspec, "shared.rb" => %(gem "beta"\n),
              "app/Gemfile.lock" => "PATH\n  remote: ../own\n  specs:\n    own (1.0.0)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  own!\n" }
    with_project(files) do |root|
      dir = File.join(root, "app")
      git(dir, "init", "-b", "main")
      commit(dir, {})

      expect(changed_since(dir, "HEAD").names).to be_empty
    end
  end

  it "selects findings of changed gems and of gems that a changed gem makes redundant" do
    with_project("Gemfile" => "") do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, {})
      File.write(File.join(dir, "Gemfile"), %(gem "added"\n))
      results = [["added", nil], ["extra", "added"], ["other", nil]].map do |name, provider|
        GemXray::Result.new(gem_name: name, gemfile_line: 1, reasons: [], severity: :warning, provided_by: provider)
      end

      expect(changed_since(dir, "HEAD").select(results).map(&:gem_name)).to eq(%w[added extra])
    end
  end

  it "selects findings that changes in the code cause" do
    stub_installed_gems(%w[Moved Gone Kept Dead Tool].to_h { |name| [name.downcase, { "#{name.downcase}.rb" => "module #{name}\nend\n" }] })
    ["", "api app/"].each do |directory|
      files = { "Gemfile" => %w[moved gone kept dead tool].map { |name| "gem '#{name}', '1.0.0'\n" }.join,
                "é.rb" => "Gone\nKept\n", "lib/a.rb" => "Kept\n", "lib/b.rb" => "Moved\n", "lib/user.rb" => "", "lib/old.rb" => "Tool\n" }
      with_project(files.transform_keys { |name| directory + name }) do |dir|
        project = File.join(dir, directory).chomp("/")
        git(dir, "init", "-b", "main")
        commit(dir, {})
        File.rename("#{project}/lib/b.rb", "#{project}/c.rb")
        File.delete("#{project}/é.rb")
        File.write("#{project}/lib/user.rb", "Tool\n")

        unused = %w[gone dead].map { |name| GemXray::Result.new(gem_name: name, reasons: [GemXray::Result::Reason.new(type: :unused, detail: "unused", severity: :danger)]) }
        missing = %w[lib/user.rb lib/old.rb].map do |path|
          place = GemXray::Result::Location.new("#{project}/#{path}", 1)
          GemXray::Result.new(gem_name: path, gemfile_line: 5, reasons: [GemXray::Result::Reason.new(type: :missing, detail: "#{path} uses Tool", severity: :warning, place: place)])
        end

        changed = changed_since(project, "HEAD")
        expect(changed.names).to eq([])
        expect(changed.select(unused + missing).map(&:gem_name)).to eq(%w[gone lib/user.rb])
      end
    end
  end

  it "selects findings that a new version of Ruby or Rails causes" do
    lock = lambda do |rails, ruby|
      lockfile("same").sub("same (1.0)", "rails (#{rails})\n    foreigner (1.0)") + "\nRUBY VERSION\n   ruby #{ruby}p0\n"
    end
    with_project("app/Gemfile" => %w[rails foreigner].map { |name| "gem '#{name}'\n" }.join, "app/Gemfile.lock" => "", "app/a.rb" => %(require "csv"\n)) do |dir|
      project = "#{dir}/app"
      git(dir, "init", "-b", "main")
      git(dir, "commit", "--allow-empty", "-m", "Start")
      commit(project, "Gemfile.lock" => lock.call("4.1.0", "3.3.1"))
      version = GemXray::Result.new(gem_name: "foreigner", reasons: [GemXray::Result::Reason.new(type: :version_redundant, detail: "since Rails 4.2", severity: :warning)])
      bundled = GemXray::Result.new(gem_name: "csv", reasons: [GemXray::Result::Reason.new(type: :missing, detail: "a.rb requires csv", severity: :warning)])
      selected = lambda do |rails, ruby, *findings|
        commit(project, "Gemfile.lock" => lock.call(rails, ruby))
        changed_since(project, "HEAD^1").select(findings).map(&:gem_name)
      end

      expect(selected.call("4.2.0", "3.3.1", version)).to eq(["foreigner"])
      expect(selected.call("4.2.1", "3.3.2", version)).to eq([])
      expect(selected.call("4.2.1", "3.4.0", version, bundled)).to eq(["csv"])
      expect(selected.call("4.2.1", "4.0.0", version, bundled)).to eq([])
      expect(changed_since(project, "HEAD~5").select([version])).to eq([version])
    end
  end

  def scan_since(dir, revision, only)
    out = StringIO.new
    GemXray::CLI.start(["scan", "--only", only, "--since", revision, "--format", "json", "--gemfile", "#{dir}/Gemfile"], out: out, err: StringIO.new)
    JSON.parse(out.string).fetch("results").map { |finding| finding.fetch("gem_name") }
  end

  it "shows no older findings when Git lacks the versions or the Gemfile needs other files" do
    gemfile = %(abort "Run setup" unless File.exist?("\#{__dir__}/setup.rb")\ngem "rails", ">= 4.0"\ngem "foreigner"\n)
    lock = lockfile("foreigner").sub("specs:\n", "specs:\n    rails (4.2.0)\n")
    files = { "Gemfile" => gemfile, "setup.rb" => "", "a.rb" => %(require "csv"\n), "Gemfile.lock" => lock, ".ruby-version" => "3.4.1\n" }
    [{}, { ".gitignore" => "Gemfile.lock\n.ruby-version\n" }].each do |ignored|
      with_project(files.merge(ignored)) do |dir|
        git(dir, "init", "-b", "main")
        commit(dir, {})

        expect(scan_since(dir, "HEAD", "version,missing")).to eq([])
      end
    end
  end

  it "shows gems that are gone although the code still needs them" do
    stub_installed_gems("kt-paperclip" => { "kt-paperclip.rb" => "", "paperclip.rb" => "module Paperclip\nend\n", "paperclip/matchers.rb" => "" })
    private_gem = "GEM\n  remote: https://gems.example.com/\n  specs:\n    acme (1.0.0)\n\n"
    code = %(require "paperclip/matchers"\nrequire "octokit/client"\nPaperclip\nFaraday.new\nAcme.call\n)
    names = %w[faraday json octokit paperclip sawyer]
    before = private_gem + lockfile("rack", *names)
    with_project("Gemfile" => "", "Gemfile.lock" => before, "app/a.rb" => code, "app/b.rb" => "Sawyer if defined?(Sawyer)\n") do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, {})
      expect(changed_since(dir, "HEAD").removed_gems).to eq([])
      commit(dir, "Gemfile.lock" => lockfile("rack", "kt-paperclip"))

      config = build_config(dir, only: ["missing"], ruby_version: "3.4")
      config.removed_gems = changed_since(dir, "HEAD^1").removed_gems
      # RubyGems.org must not learn the names of private gems.
      expect(GemXray::GemMetadataResolver).to receive(:new).with(hash_including(unpublished: ["acme"])).and_call_original
      results = GemXray::Scanner.new(config).run.results
      expect(config.removed_gems.map(&:name)).to match_array(["acme", *names])
      expect(results.map { |result| [result.gem_name, result.severity] }).to eq([["acme", :warning], ["faraday", :warning], ["octokit", :warning]])
      expect(results.map { |result| result.reasons.first.detail }).to include('app/a.rb requires "octokit/client", but Gemfile.lock no longer contains the gem')
      expect(results.first.suggestion).to eq('Add gem "acme" to Gemfile, with its own source instead of RubyGems.org, or remove the code that needs it')
    end
  end

  it "accepts a successor that has the method with the name of the removed gem" do
    stub_installed_gems(%w[state_machine state_machines].to_h { |name| [name, { "#{name}.rb" => "module #{name.delete('_').capitalize}\n  def state_machine\n  end\nend\n" }] })
    with_project("Gemfile" => "", "Gemfile.lock" => lockfile("rack", "state_machine"), "app/models/a.rb" => "class A\n  state_machine :b\nend\n") do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, {})
      commit(dir, "Gemfile.lock" => lockfile("rack", "state_machines"))
      expect(scan_since(dir, "HEAD^1", "missing")).to eq([])
    end
  end

  it "looks at all code outside of tests for removed gems" do
    stub_installed_gems("fetcher-ruby" => { "fetcher-ruby.rb" => "module Fetcher\n  class Client\n  end\nend\n" })
    with_project("Gemfile" => "", "Gemfile.lock" => lockfile("rack", "fetcher-ruby"), "app/models/a.rb" => "", "engine/engine.gemspec" => "") do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, {})
      commit(dir, "Gemfile.lock" => lockfile("rack"))
      found = lambda do |path, code = "Fetcher::Client.new\n"|
        FileUtils.mkdir_p(File.dirname("#{dir}/#{path}"))
        File.write("#{dir}/#{path}", code)
        scan_since(dir, "HEAD^1", "missing").any?.tap { File.delete("#{dir}/#{path}") }
      end

      paths = %w[lib/a.rb lib/tasks/a.rake db/seeds.rb config/routes.rb config/environments/development.rb
                 spec/a_spec.rb lib/generators/a/templates/b.rb engine/lib/a.rb]
      expect(paths.select { |path| found.call(path) }).to eq(paths.first(5))
      expect(found.call("script/a.rb", "#!/usr/bin/env ruby\nFetcher::Client.new\n")).to be(false)
      expect(found.call("lib/a.rb", "Fetcher::Client.new if defined?(Fetcher)\n")).to be(false)
    end
  end

  it "recognizes helpers of the removed gem in views" do
    stub_installed_gems("simple_form" => { "simple_form.rb" => "module SimpleForm\n  def simple_form_for(record)\n  end\nend\n" })
    with_project("Gemfile" => "", "Gemfile.lock" => lockfile("rack", "simple_form"), "app/views/a.html.erb" => "") do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, {})
      commit(dir, "Gemfile.lock" => lockfile("rack"))
      found = lambda do |name, content|
        File.write("#{dir}/app/views/#{name}", content)
        scan_since(dir, "HEAD^1", "missing").any?.tap { File.delete("#{dir}/app/views/#{name}") }
      end

      expect(found.call("b.html.erb", "<p>\n<%= simple_form_for @a do |f| %>\n<% end %>\n")).to be(true)
      expect(found.call("b.html.erb", "<%-\n  simple_form_for(@a) -%>\n")).to be(true)
      expect(found.call("b.html.haml", "%div= simple_form_for @a do |f|\n")).to be(true)
      expect(found.call("b.html.haml", "!= simple_form_for @a do |f|\n")).to be(true)
      expect(found.call("b.html.slim", "div\n  == simple_form_for @a do |f|\n")).to be(true)
      expect(found.call("b.html.erb", "simple_form_for\n<%# simple_form_for @a %>\n<%= t 'simple_form_for' %>\n")).to be(false)
      expect(found.call("b.html.erb", "<% if defined?(SimpleForm) %><%= simple_form_for @a %><% end %>\n")).to be(false)
      expect(found.call("b.html.haml", "-# simple_form_for @a\n%p simple_form_for\n")).to be(false)
    end
  end

  it "recognizes a call with the name of the removed gem in a class, but not an attribute or a method of the project" do
    stub_installed_gems("audited" => { "audited.rb" => "module Audited\n  def audited(options = {})\n  end\nend\n" }, "mail" => { "mail.rb" => "module Mail\nend\n" })
    with_project("Gemfile" => "", "Gemfile.lock" => lockfile("rack", "audited", "mail"),
                 "app/models/a.rb" => "class A\n  mail :daily\n\n  def b\n    audited\n  end\nend\n") do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, {})
      commit(dir, "Gemfile.lock" => lockfile("rack"))
      expect(scan_since(dir, "HEAD^1", "missing")).to eq([])

      File.write("#{dir}/app/models/b.rb", "class B\n  audited only: :name\nend\n")
      expect(scan_since(dir, "HEAD^1", "missing")).to eq(["audited"])

      File.write("#{dir}/app/models/c.rb", "module C\n  def audited(*)\n  end\nend\n")
      expect(scan_since(dir, "HEAD^1", "missing")).to eq([])
    end
  end

  it "tells which of the lockfiles cannot be read" do
    conflict = "<<<<<<< HEAD\n#{lockfile('rack')}=======\n>>>>>>> other\n"
    with_project("Gemfile" => "", "Gemfile.lock" => conflict) do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, {})
      expect { changed_since(dir, "HEAD") }.to raise_error(GemXray::Error, "cannot compare the lockfiles: Gemfile.lock contains merge conflicts.")

      File.write("#{dir}/Gemfile.lock", lockfile("rack"))
      expect { changed_since(dir, "HEAD") }.to raise_error(GemXray::Error, /: Gemfile\.lock of commit \h{7} contains merge conflicts\.\z/)
    end
  end

  it "recognizes calls of methods that only the removed gem had" do
    stub_installed_gems("ancestry" => { "ancestry.rb" => "module Ancestry\n  def has_ancestry(options = {})\n  end\nend\n" })
    with_project("Gemfile" => "", "Gemfile.lock" => lockfile("rack", "ancestry"), "app/models/a.rb" => "class A\n  has_ancestry\nend\n") do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, {})
      commit(dir, "Gemfile.lock" => lockfile("rack"))
      expect(scan_since(dir, "HEAD^1", "missing")).to eq(["ancestry"])

      File.write("#{dir}/app/models/b.rb", "def has_ancestry\nend\n")
      expect(scan_since(dir, "HEAD^1", "missing")).to eq([])
    end
  end

  it "names the removed gem that has the constant, and not those that share its namespace" do
    stub_installed_gems("aws-sdk-core" => { "aws-sdk-core.rb" => "module Aws\nend\n" }, "aws-sdk-s3" => { "aws-sdk-s3.rb" => "module Aws\n  module S3\n  end\nend\n" },
                        "aws-sdk-sqs" => { "aws-sdk-sqs.rb" => "module Aws\n  module SQS\n  end\nend\n" })
    services = "    aws-sdk-s3 (1.0.0)\n      aws-sdk-core\n    aws-sdk-sqs (1.0.0)\n      aws-sdk-core\n"
    before = lockfile("rack").sub("specs:\n", "specs:\n    aws-sdk-core (1.0.0)\n#{services}")
    with_project("Gemfile" => "", "Gemfile.lock" => before, "lib/a.rb" => "Aws.config\nAws::S3.new\n") do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, {})
      commit(dir, "Gemfile.lock" => lockfile("rack"))
      expect(scan_since(dir, "HEAD^1", "missing")).to eq(["aws-sdk-s3"])

      File.write("#{dir}/lib/a.rb", "Aws.config\n")
      expect(scan_since(dir, "HEAD^1", "missing")).to eq(["aws-sdk-s3"])
    end
  end

  it "shows gems that production lacks after another gem is gone" do
    stub_installed_gems("clock" => { "clock.rb" => "module Clock\nend\n" }, "host" => { "host.rb" => "module Host\nend\n" })
    locked = lambda do |*names|
      "GEM\n  remote: https://rubygems.org/\n  specs:\n    clock (1.0.0)\n#{"    host (1.0.0)\n      clock\n" if names.any?}\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  clock\n"
    end
    files = { "Gemfile" => %(gem "host"\ngem "clock", group: :test\n), "Gemfile.lock" => locked.call("host"), "app/models/a.rb" => "Clock.now\nHost\n" }
    with_project(files) do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, {})
      commit(dir, "Gemfile" => %(gem "clock", group: :test\n), "Gemfile.lock" => locked.call)
      expect(scan_since(dir, "HEAD^1", "missing")).to eq(%w[clock host])

      commit(dir, "other.rb" => "1\n")
      expect(scan_since(dir, "HEAD^1", "missing")).to eq([])
    end
  end

  it "shows what another version brings in, but not what was there before" do
    advisory = lambda do |directory, name, cve, unaffected, patched|
      { "advisory-db/#{directory}/#{name}/CVE-#{cve}.yml" => <<~YAML }
        cve: #{cve}
        title: Vulnerable
        unaffected_versions: ["< #{unaffected}"]
        patched_versions: [">= #{patched}"]
      YAML
    end
    locked = ->(rack, bundler) { "#{lockfile("rack").sub("1.0", rack)}  rack\n\nBUNDLED WITH\n   #{bundler}\n" }
    gemfile = ->(ruby) { "ruby #{ruby}\ngem \"rack\"\n" }
    files = {
      "Gemfile" => gemfile.call('"3.4.20"'), "Gemfile.lock" => locked.call("1.0", "4.0.6"),
      **advisory.call("gems", "rack", "2020-1", "1.0", "3.0"), **advisory.call("gems", "rack", "2020-2", "2.0", "3.0"),
      **advisory.call("gems", "bundler", "2020-3", "1.0", "2.2.33"), **advisory.call("rubies", "ruby", "2020-4", "3.0", "3.4.13")
    }
    with_project(files) do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, ".gemxray.yml" => "security:\n  advisory_db_path: #{dir}/advisory-db\n")
      found = lambda do |changes|
        commit(dir, changes)
        scan_since(dir, "HEAD^1", "security")
      end

      expect(found.call("Gemfile.lock" => locked.call("1.1", "4.0.6"))).to eq([])
      expect(found.call("Gemfile.lock" => locked.call("2.0", "4.0.6"))).to eq(["rack"])
      expect(found.call("Gemfile.lock" => locked.call("2.1", "2.1.4"))).to eq(["bundler"])
      expect(found.call("Gemfile" => gemfile.call('"3.4.1"'))).to eq(["ruby"])
      expect(found.call("Gemfile" => gemfile.call('"3.4.2"'))).to eq([])
      expect(found.call(".ruby-version" => "3.4.20\n")).to eq([])
      expect(found.call("Gemfile" => gemfile.call('file: ".ruby-version"'))).to eq([])
      expect(found.call(".ruby-version" => "3.4.1\n")).to eq(["ruby"])
      expect(found.call(".ruby-version" => "3.4.20\n", "Dockerfile" => "FROM ruby:3.4.20\n")).to eq([])
      expect(found.call("Dockerfile" => "FROM ruby:3.4.1\n")).to eq(["ruby"])
      expect(found.call("a.rb" => "1\n")).to eq([])
      expect(found.call("Dockerfile.dev" => "FROM ruby:3.4.1\n")).to eq([])
      expect(found.call("Dockerfile" => "", "Dockerfile.dev" => "")).to eq([])
      expect(found.call("Dockerfile.ci" => "FROM ruby:3.4.1\n")).to eq(["ruby"])
      expect(found.call("Dockerfile.ci" => "")).to eq([])
      FileUtils.mkdir_p(File.join(dir, "docker"))
      expect(found.call("docker/Dockerfile" => "FROM ruby:3.4.1\n")).to eq(["ruby"])
      expect(found.call("a.rb" => "2\n")).to eq([])
    end
  end

  it "shows yanked versions, other licenses, and ended support that another version brings in" do
    allow(Date).to receive(:today).and_return(Date.new(2026))
    licenses = instance_double(GemXray::LicenseFetcher)
    allow(GemXray::LicenseFetcher).to receive(:new).and_return(licenses)
    allow(licenses).to receive(:fetch) do |name, version:, **|
      GemXray::LicenseFetcher::GemLicenseInfo.new(name: name, licenses: { "1.0" => ["MIT"], "2.0" => ["SSPL-1.0"] }.fetch(version.to_s, []))
    end
    releases = instance_double(GemXray::DeprecatedGemFetcher)
    allow(GemXray::DeprecatedGemFetcher).to receive(:new).and_return(releases)
    allow(releases).to receive(:fetch) do |name, version:, **|
      GemXray::DeprecatedGemFetcher::GemDeprecationInfo.new(name: name, version: version.to_s, yanked: version.to_s == "2.0")
    end
    locked = ->(version) { lockfile("same").sub("1.0", version) }
    with_project("Gemfile" => %(gem "same"\n), "Gemfile.lock" => locked.call("1.0"), ".ruby-version" => "3.4.1\n", "advisory-db/gems/a/.keep" => "") do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, ".gemxray.yml" => "license:\n  allowed: [MIT]\nsecurity:\n  advisory_db_path: advisory-db\n")
      commit(dir, "Gemfile.lock" => locked.call("2.0"), ".ruby-version" => "3.1.7\n")
      found = -> { %w[license deprecated security].map { |only| scan_since(dir, "HEAD^1", only) } }

      expect(found.call).to eq([["same"], ["same"], ["ruby"]])
      commit(dir, "a.rb" => "1\n")
      expect(found.call).to eq([[], [], []])
      commit(dir, "Gemfile.lock" => locked.call("3.0"))
      expect(found.call).to eq([["same"], [], []])
    end
  end

  it "shows all findings of a project that the change adds" do
    lock = "#{lockfile("same")}  same\n\nBUNDLED WITH\n   2.1.4\n"
    files = { "README.md" => "", "advisory-db/gems/bundler/CVE-2020-1.yml" => %(cve: 2020-1\npatched_versions: [">= 2.2"]\n), ".gitignore" => "ignored\n" }
    with_project(files) do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, {})
      %w[web ignored].each do |name|
        FileUtils.mkdir_p("#{dir}/#{name}")
        { "Gemfile" => %(gem "same"\n), "Gemfile.lock" => lock, ".gemxray.yml" => "security:\n  advisory_db_path: ../advisory-db\n" }
          .each { |file, content| File.write("#{dir}/#{name}/#{file}", content) }
      end

      expect(scan_since("#{dir}/web", "HEAD", "security")).to eq(["bundler"])
      expect(scan_since("#{dir}/ignored", "HEAD", "security")).to eq([])
      commit(dir, {})
      expect(scan_since("#{dir}/web", "HEAD^", "security")).to eq(["bundler"])
      commit(dir, "web/Gemfile" => %(# A comment\ngem "same"\n))
      expect(scan_since("#{dir}/web", "HEAD^", "security")).to eq([])
    end
  end

  it "shows vulnerabilities of Ruby if the change adds the file with its version" do
    advisory = %(cve: 2020-1\npatched_versions: [">= 3.4.13"]\n)
    files = { "Gemfile" => %(gem "same"\n), "Gemfile.lock" => lockfile("same"), "advisory-db/gems/a/.keep" => "",
              "advisory-db/rubies/ruby/CVE-2020-1.yml" => advisory }
    with_project(files) do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, ".gemxray.yml" => "security:\n  advisory_db_path: advisory-db\n")
      File.write("#{dir}/.ruby-version", "3.4.1\n")

      expect(scan_since(dir, "HEAD", "security")).to eq(["ruby"])
      File.write("#{dir}/.git/info/exclude", ".ruby-version\n")
      expect(scan_since(dir, "HEAD", "security")).to eq([])
      File.write("#{dir}/.git/info/exclude", "")
      commit(dir, {})
      expect(scan_since(dir, "HEAD^", "security")).to eq(["ruby"])
      File.delete("#{dir}/.ruby-version")
      commit(dir, "mise.toml" => %([tools]\nruby = "3.4.1"\n))
      expect(scan_since(dir, "HEAD^", "security")).to eq([])
    end
  end

  it "follows a link to the version of Ruby" do
    with_project(".ruby-version" => "3.4.1\n", "web/Gemfile" => %(gem "same"\n), "web/Gemfile.lock" => lockfile("same"), "web/a.rb" => %(require "csv"\n)) do |dir|
      File.symlink("../.ruby-version", "#{dir}/web/.ruby-version")
      git(dir, "init", "-b", "main")
      commit(dir, {})

      expect(scan_since("#{dir}/web", "HEAD", "missing")).to eq([])
    rescue NotImplementedError, Errno::EACCES
      skip "Windows needs a permission for links"
    end
  end

  it "compares the version of Ruby at the top of the repository" do
    files = { ".ruby-version" => "3.4.1\n", "web/Gemfile" => %(gem "same"\n), "web/Gemfile.lock" => lockfile("same"), "web/a.rb" => %(require "csv"\n) }
    with_project(files) do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, {})
      expect(scan_since("#{dir}/web", "HEAD", "missing")).to eq([])

      commit(dir, ".ruby-version" => "3.3.1\n")
      commit(dir, ".ruby-version" => "3.4.1\n")
      expect(scan_since("#{dir}/web", "HEAD^", "missing")).to eq(["csv"])
    end
  end

  it "goes on without version files that it may not read" do
    with_project(".ruby-version" => "3.3.1\n", "Gemfile" => %(gem "same"\n), "Gemfile.lock" => lockfile("same"), "a.rb" => %(require "csv"\n)) do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, {})
      File.write("#{dir}/.ruby-version", "3.4.1\n")
      File.write("#{dir}/mise.toml", "")
      File.chmod(0o000, "#{dir}/mise.toml")
      expect(scan_since(dir, "HEAD", "missing")).to eq(["csv"])
    end
  end

  it "reads new files and directories outside of the project" do
    files = { "web/Gemfile" => %(gem "same"\n), "web/Gemfile.lock" => lockfile("same"), "web/.ruby-version" => "3.4.1\n", "shared/a.rb" => "1\n" }
    with_project(files) do |dir|
      File.write("#{dir}/web/.gemxray.yml", "scan_dirs: ['#{dir}/shared']\n")
      git(dir, "init", "-b", "main")
      commit(dir, {})
      File.write("#{dir}/web/b.rb", %(require "csv"\n))
      expect(scan_since("#{dir}/web", "HEAD", "missing")).to eq(["csv"])

      File.delete("#{dir}/web/b.rb")
      File.write("#{dir}/shared/a.rb", %(require "csv"\n))
      expect(scan_since("#{dir}/web", "HEAD", "missing")).to eq(["csv"])
    end
  end

  it "explains that Git is not installed" do
    with_project("Gemfile" => "") do |dir|
      allow(Open3).to receive(:capture3).and_raise(Errno::ENOENT, "git")

      expect { changed_since(dir, "main") }.to raise_error(GemXray::Error, "--since needs Git, which is not installed")
    end
  end

  it "explains that the revision is unknown" do
    with_project("Gemfile" => "") do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, {})

      expect { changed_since(dir, "nope") }.to raise_error(GemXray::Error, /cannot compare with nope: .*nope.*shallow clone/)
    end
  end
end
