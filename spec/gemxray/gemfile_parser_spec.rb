# frozen_string_literal: true

RSpec.describe GemXray::GemfileParser do
  it "reads the source after a byte order mark" do
    with_project("Gemfile" => %(\uFEFFsource "https://gems.example.test"\ngem "secret"\nraise "stop"\n)) do |dir|
      parser = described_class.new(File.join(dir, "Gemfile"))

      expect(parser.parse.map { |entry| [entry.name, parser.from_rubygems_org?(entry)] }).to eq([["secret", false]])
    end
  end

  it "reads a comment on the first line after a byte order mark" do
    with_project("Gemfile" => %(\uFEFFruby "3.4.12" # gemxray:ignore security\ngem "rake"\n)) do |dir|
      parser = described_class.new(File.join(dir, "Gemfile"))

      expect([parser.ignored_analyzers, parser.warnings]).to eq([{ "ruby" => [:security] }, []])
    end
  end

  it "only warns about a Gemfile in UTF-16, which Ruby cannot read" do
    with_project({}) do |dir|
      path = File.join(dir, "Gemfile")
      File.binwrite(path, %(\uFEFFgem "rake"\n).encode("utf-16le"))
      parser = described_class.new(path)

      expect([parser.parse, parser.ignored_analyzers, parser.warnings]).to match([[], {}, [/could not be evaluated/]])
    end
  end

  it "reads the gem after a byte order mark in a Gemfile that cannot be evaluated" do
    with_project("Gemfile" => %(\uFEFFgem "first"\ngem "second"\nraise "stop"\n)) do |dir|
      expect(described_class.new(File.join(dir, "Gemfile")).parse.map { |entry| [entry.name, entry.line_number] }).to eq([["first", 1], ["second", 2]])
    end
  end

  it "keeps the output of commands in the Gemfile out of the report" do
    with_project("Gemfile" => %(system("echo from a command")\nSTDOUT.puts "from the constant"\ngem "rack"\n)) do |dir|
      scan = lambda do
        described_class.new(File.join(dir, "Gemfile")).parse
        STDOUT.puts "report"
      end

      expect { expect(&scan).to output("report\n").to_stdout_from_any_process }
        .to output(/from a command\s+from the constant/).to_stderr_from_any_process
    end
  end

  it "keeps what the Gemfile prints out of the report" do
    gemfile = %(puts "settings are missing"\n$stdout.print "more"\nsource "https://rubygems.org"\ngem "rack"\n)
    with_project("Gemfile" => gemfile) do |dir|
      parse = -> { GemXray::GemfileParser.new(File.join(dir, "Gemfile")).parse }

      expect { expect(parse.call.map(&:name)).to eq(["rack"]) }
        .to output("settings are missing\nmore").to_stderr.and output("").to_stdout
    end
  end

  it "knows the lines of entries that share them with other code, but does not let clean touch them" do
    gemfile = <<~GEMFILE
      source "https://rubygems.org"
      if true then gem "alpha" end # gemxray:ignore unused
      gem "beta"; gem "gamma"
      gem "delta"
      delta = true && gem("delta")
      %w[epsilon].each { |name| gem name }
      def extra(name)
        gem name
      end
      extra "zeta"
      eval_gemfile "more.rb"
      gem "theta"
      gem "iota"; settings = 1
    GEMFILE
    with_project("Gemfile" => gemfile, "more.rb" => %(\nputs(gem("eta") && ""))) do |dir|
      path = File.join(dir, "Gemfile")
      parser = described_class.new(path)
      entries = expect { parser.parse }.to(output.to_stderr) && parser.parse
      # Bundler keeps both entries of delta.
      lines = entries.group_by(&:name).transform_values { |group| group.flat_map { |entry| [entry.line_number, *entry.untaken_lines.map(&:first)] } }
      expect(lines).to eq("alpha" => [2], "beta" => [3], "gamma" => [3], "delta" => [4, 5], "epsilon" => [6], "zeta" => [10],
                          "eta" => [2], "theta" => [12], "iota" => [13])
      expect(entries.find { |entry| entry.name == "eta" }.gemfile_path).to eq(File.join(dir, "more.rb"))
      expect(parser.ignored_analyzers).to eq("alpha" => [:unused])

      results = entries.map do |entry|
        GemXray::Result.new(gem_name: entry.name, gemfile_line: entry.line_number, gemfile_path: entry.gemfile_path, untaken_lines: entry.untaken_lines)
      end.group_by(&:gem_name).values.map { |group| group.reduce(:merge!) }
      outcome = nil
      expect { outcome = GemXray::Editors::GemfileEditor.new(path).apply(results, dry_run: false, comment: false) }.to output.to_stderr
      expect(outcome.removed).to eq(["theta"])
      expect(outcome.skipped).to match_array(lines.keys - ["theta"])
      expect(File.read(path)).to eq(gemfile.sub(%(gem "theta"\n), ""))
    end
  end

  it "accepts an ignore comment on an entry that depends on a condition" do
    gemfile = %(if false then gem "alpha" end # gemxray:ignore unused\n%w[beta].each do |name|\n  gem name # gemxray:ignore unused\nend\n)
    with_project("Gemfile" => gemfile) do |dir|
      parser = described_class.new(File.join(dir, "Gemfile"))

      expect(parser.ignored_analyzers).to be_empty
      expect(parser.warnings).to contain_exactly(/\AGemfile:3: gemxray:ignore has no effect/)
    end
  end

  it "follows overrides that drop or replace a dependency, which the lockfile still lists" do
    skip "Bundler #{Bundler::VERSION} has no such overrides" unless defined?(Bundler::Override) && Bundler::Override.respond_to?(:rewrite_dependencies)

    overrides = %(override "a", with: nil, in: "web"\noverride "b", with: "c", in: "web", version: "1.0"\n)
    specs = "    a (1.0)\n    b (1.0)\n    c (1.0)\n    other (1.0)\n      a\n      b\n    web (1.0)\n      a\n      b (>= 2)\n"
    with_project("Gemfile" => %(gem "web"\ngem "other"\n#{overrides}), "Gemfile.lock" => "GEM\n  specs:\n#{specs}") do |project_dir|
      parser = described_class.new(File.join(project_dir, "Gemfile"))
      parser.parse
      tree = parser.dependency_tree.transform_values { |edges| edges.map { |edge| "#{edge.name} #{edge.requirement}" } }

      expect(tree).to include("web" => ["c = 1.0"], "other" => ["a >= 0", "b >= 0"])
    end
  end

  it "parses gem entries, dependency tree, and runtime versions" do
    with_project(sample_project_files) do |project_dir|
      parser = described_class.new(File.join(project_dir, "Gemfile"))
      gems = parser.parse

      mail = gems.find { |entry| entry.name == "mail" }
      awesome_print = gems.find { |entry| entry.name == "awesome_print" }

      expect(mail.line_number).to eq(4)
      expect(mail.groups).to eq([])
      expect(awesome_print.groups).to contain_exactly(:development, :test)
      expect(parser.dependency_tree.fetch("mail").map(&:name)).to include("net-imap", "net-pop", "net-smtp")
      expect(parser.ruby_version).to eq("3.2.2")
      expect(parser.rails_version(gems)).to eq("7.1.3")
    end
  end

  it "captures multiline declaration ranges and inline options" do
    with_project(multiline_project_files) do |project_dir|
      parser = described_class.new(File.join(project_dir, "Gemfile"))
      gems = parser.parse

      mail = gems.find { |entry| entry.name == "mail" }
      fancy_tool = gems.find { |entry| entry.name == "fancy_tool" }
      awesome_print = gems.find { |entry| entry.name == "awesome_print" }

      expect(mail.line_number).to eq(4)
      expect(mail.end_line).to eq(6)
      expect(mail.require_names).to include("mail")

      expect(fancy_tool.line_number).to eq(7)
      expect(fancy_tool.end_line).to eq(9)
      expect(fancy_tool.require_names).to eq([])
      expect(fancy_tool.options).to include(github: "example/fancy_tool", require: false)

      expect(awesome_print.groups).to include(:development, :test)
      expect(awesome_print.end_line).to eq(13)
    end
  end

  it "leaves out the project's own gem when the Gemfile uses gemspec" do
    with_project(
      "Gemfile" => %(source "https://rubygems.org"\ngemspec\ngem "rake"\n),
      "demo.gemspec" => <<~RUBY
        Gem::Specification.new do |spec|
          spec.name = "demo"
          spec.version = "1.0.0"
          spec.summary = "demo"
          spec.authors = ["demo"]
          spec.add_development_dependency "minitest"
        end
      RUBY
    ) do |project_dir|
      gems = described_class.new(File.join(project_dir, "Gemfile")).parse

      expect(gems.map(&:name)).to contain_exactly("minitest", "rake")
    end
  end

  it "evaluates a Gemfile that reads a file next to it from another directory" do
    with_project("Gemfile" => %(File.read(".tools").split.each { |name| gem name }\n), ".tools" => "rake rack\n") do |project_dir|
      parser = described_class.new(File.join(project_dir, "Gemfile"))

      expect(parser.parse.map(&:name)).to contain_exactly("rake", "rack")
      expect(parser.warnings).to be_empty
    end
  end

  it "warns when it has to read the Gemfile without evaluating it" do
    with_project("Gemfile" => %(gem "rake"\nraise "boom"\n)) do |project_dir|
      parser = described_class.new(File.join(project_dir, "Gemfile"))

      expect(parser.parse.map(&:name)).to eq(["rake"])
      expect(parser.warnings).to include(/could not be evaluated.*Gemfile:2: boom\z/)
    end
    with_project("Gemfile" => "gem \"rake\"\ngem \"rack\", (\n") do |project_dir|
      parser = described_class.new(File.join(project_dir, "Gemfile"))

      expect(parser.parse.map(&:name)).to eq(["rake"])
      expect(parser.warnings).to include(/could not be evaluated/)
    end
  end

  it "names the place of an error in a file that the Gemfile evaluates" do
    with_project("Gemfile" => %(gem "rake"\neval_gemfile "extra.rb"\n), "extra.rb" => %(gem "rack"\n\nraise "boom"\n)) do |project_dir|
      parser = described_class.new(File.join(project_dir, "Gemfile"))
      parser.parse

      expect(parser.warnings).to include(/extra\.rb:3: boom\z/)
    end
  end

  it "leaves out plugins of Bundler" do
    with_project("Gemfile" => %(source "https://rubygems.org"\nplugin "bundler-example", "~> 1.0"\ngem "rack"\n)) do |project_dir|
      expect(described_class.new(File.join(project_dir, "Gemfile")).parse.map(&:name)).to eq(["rack"])
    end
  end

  it "names the line of a syntax error in the Gemfile" do
    with_project("Gemfile" => %(source "https://rubygems.org"\n\n<<<<<<< HEAD\ngem "rake"\n=======\ngem "rack"\n>>>>>>> topic\n)) do |project_dir|
      parser = described_class.new(File.join(project_dir, "Gemfile"))
      parser.parse

      expect(parser.warnings).to include(/Gemfile:3: syntax error, unexpected <</)

      File.write(File.join(project_dir, "Gemfile"), "gem 'rake'\nfoo(\n")
      parser = described_class.new(File.join(project_dir, "Gemfile"))
      parser.parse
      expect(parser.warnings).to include(/Gemfile:\d: syntax error, unexpected end-of-input/)
    end
  end

  it "reads a Gemfile with invalid characters in a comment" do
    with_project("Gemfile" => %(# \xFF\ngem "rake"\n)) do |project_dir|
      expect(described_class.new(File.join(project_dir, "Gemfile")).parse.map(&:line_number)).to eq([2])
    end
  end

  it "stops at a lockfile that cannot be read instead of ignoring it" do
    lock = "GEM\n  specs:\n<<<<<<< HEAD\n    rake (13.0.0)\n=======\n    rake (13.1.0)\n>>>>>>> topic\n"
    with_project("Gemfile" => %(gem "rake"\n), "Gemfile.lock" => lock) do |project_dir|
      parser = described_class.new(File.join(project_dir, "Gemfile"))

      expect { parser.locked_versions }.to raise_error(GemXray::Error, /Gemfile.lock could not be read: .*merge conflicts/)
    end
  end

  it "reads the Ruby version from version files unless one is given" do
    files = [
      [".ruby-version", "ruby-3.3.1\n"], [".ruby-version", "# 3.4.0\n3.3.1\n"], [".ruby-version", "\uFEFF3.3.1\r\n"],
      [".ruby-version", "\uFEFF3.3.1\n".encode("utf-16le").b], [".tool-versions", "nodejs 22.1.0\nruby 3.3.1\n"],
      ["mise.toml", %([tools]\nnode = "22.1.0"\nruby = "3.3.1"\n)], [".mise.toml", "[tools]\nruby = '3.3.1' # \xFF\n"]
    ]
    files.each do |name, content|
      with_project("Gemfile" => "", name => content) do |dir|
        path = File.join(dir, "Gemfile")

        expect(described_class.new(path).ruby_version).to eq("3.3.1")
        expect(described_class.new(path, ruby_version: "4.0").ruby_version).to eq("4.0")
      end
    end
  end

  it "prefers version files to an outdated Ruby version in the lockfile" do
    version = lambda do |locked, files|
      with_project({ "Gemfile" => "", "Gemfile.lock" => "GEM\n  specs:\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n\nRUBY VERSION\n   ruby #{locked}\n" }.merge(files)) do |dir|
        described_class.new(File.join(dir, "Gemfile")).ruby_version
      end
    end

    expect(version.call("3.3.1p55", ".ruby-version" => "3.4.9")).to eq("3.4.9")
    expect(version.call("3.3.1p55", ".ruby-version" => "3.4")).to eq("3.4")
    expect(version.call("3.4.9p82", ".ruby-version" => "3.4")).to eq("3.4.9")
    expect(version.call("3.4.9p82", ".ruby-version" => "3.4.1")).to eq("3.4.1")
    expect(version.call("3.4.9p82", {})).to eq("3.4.9")
    expect(version.call("3.3.1p55", ".ruby-version" => "3.4.9", "Gemfile" => %(ruby "3.3.1"))).to eq("3.3.1")
    expect(version.call("3.3.1p55", ".ruby-version" => "3.4.9", "Gemfile" => %(ruby ">= 3.3.1"))).to eq("3.4.9")
    expect(version.call("", "Gemfile" => %(ruby "3.3.1"))).to eq("3.3.1")
    expect(version.call("", "Dockerfile" => "FROM ruby:3.3.1\n")).to eq("3.3.1")
    expect(version.call("3.4.9p82", "Dockerfile" => "FROM ruby:3.3.1\n")).to eq("3.4.9")
    expect(version.call("3.4.0p0 (jruby 10.0.8.0)", ".ruby-version" => "jruby-10.0.8.0")).to eq("3.4.0")
  end

  it "looks for version files up to the top of the repository" do
    version = lambda do |files|
      with_project({ "repository/web/api/Gemfile" => "" }.merge(files)) do |dir|
        described_class.new(File.join(dir, "repository/web/api/Gemfile")).pinned_rubies
      end
    end
    repository = { "repository/.git/HEAD" => "", ".ruby-version" => "3.1.1" }

    expect(version.call(repository.merge("repository/mise.toml" => %(ruby = "3.3.1")))).to eq("3.3.1" => ["../../mise.toml"])
    expect(version.call(repository.merge("repository/.ruby-version" => "3.3.1", "repository/web/.tool-versions" => "ruby 3.4.9"))).to eq("3.4.9" => ["../.tool-versions"])
    expect(version.call(repository)).to eq({})
    expect(version.call(".ruby-version" => "3.1.1", "repository/.ruby-version" => "3.3.1")).to eq({})
  end

  it "goes on without version files that it may not read" do
    with_project("Gemfile" => "", ".ruby-version" => "3.4.9", "mise.toml" => %(ruby = "3.3.1"), "Dockerfile" => "FROM ruby:3.3.2") do |dir|
      %w[.ruby-version Dockerfile].each { |name| File.chmod(0o000, File.join(dir, name)) }
      skip "the user may read all files" if File.readable?(File.join(dir, "Dockerfile"))

      parser = described_class.new(File.join(dir, "Gemfile"))
      expect(parser.pinned_rubies).to eq("3.3.1" => ["mise.toml"])
      expect(parser.warnings).to contain_exactly(/\.ruby-version could not be read/, /Dockerfile could not be read/)
    end
  end

  it "finds the versions of Ruby in Dockerfiles" do
    rubies = lambda do |dockerfile, files = {}|
      with_project({ "Gemfile" => "", "Dockerfile" => dockerfile }.merge(files)) { |dir| described_class.new(File.join(dir, "Gemfile")).pinned_rubies }
    end

    expect(rubies.call("ARG RUBY_VERSION=3.4.9\nFROM docker.io/library/ruby:$RUBY_VERSION-slim AS base\n")).to eq("3.4.9" => ["Dockerfile"])
    expect(rubies.call("FROM ruby:3.4.9 AS build\nfrom --platform=linux/amd64 ruby:3.4.9-slim\n", ".ruby-version" => "3.4.9")).to eq("3.4.9" => [".ruby-version", "Dockerfile"])
    expect(rubies.call("FROM cimg/ruby:3.3.1", ".ruby-version" => "3.4.9", "Dockerfile.dev" => "FROM ruby:3.4.9@sha256:0")).to eq("3.4.9" => [".ruby-version", "Dockerfile.dev"], "3.3.1" => ["Dockerfile"])
    expect(rubies.call("# FROM ruby:3.4.9\nFROM ruby:3.4\nFROM jruby:9.4.5\nFROM node:22.1.0\nARG NODE_VERSION=22.1.0\n")).to eq({})
    expect(rubies.call("FROM ruby:3.4.9", "Gemfile" => %(ruby "3.1.4", engine: "jruby", engine_version: "9.4.5.0"))).to eq({})
  end

  it "follows the arguments of Dockerfiles to the lines with the version of Ruby" do
    found = lambda do |dockerfile|
      with_project("Gemfile" => "", "Dockerfile" => dockerfile) do |dir|
        parser = described_class.new(File.join(dir, "Gemfile"))
        parser.named_rubies.keys.to_h { |version| [version, parser.ruby_line(File.join(dir, "Dockerfile"), version)] }
      end
    end

    expect(found.call("ARG NODE=3.4.1\nARG RUBY=3.4.1-slim\nFROM node:$NODE\nFROM ruby:${RUBY}\n")).to eq("3.4.1" => 2)
    expect(found.call("ARG VERSION='3.4.1'\nARG BASE=docker.io/library/ruby:$VERSION\nFROM ${BASE} AS build\n")).to eq("3.4.1" => 1)
    expect(found.call("ARG RUBY_VERSION\nFROM ruby:${RUBY_VERSION:-3.4.1}-slim\n")).to eq("3.4.1" => 2)
    expect(found.call("ARG PATCH=1\nFROM ruby:3.4.$PATCH\n")).to eq("3.4.1" => 2)
    expect(found.call("ARG VERSION=20.1.2\nFROM node:$VERSION\nFROM ruby:$UNKNOWN\nFROM ruby\n")).to eq({})
  end

  it "finds Dockerfiles in the usual directories, but not those of other projects" do
    image = "FROM ruby:3.4.1\n"
    files = %w[docker/Dockerfile docker/web/Dockerfile.dev .dockerdev/Dockerfile Containerfile services/other/Dockerfile vendor/x/Dockerfile]
    with_project("Gemfile" => "", **files.to_h { |name| [name, image] }) do |dir|
      parser = described_class.new(File.join(dir, "Gemfile"))

      expect(parser.pinned_rubies.fetch("3.4.1")).to match_array(files.first(4))
      expect(parser.ruby_line(File.join(dir, "Containerfile"), "3.4.1")).to eq(1)
    end
  end

  it "reads the version of Ruby from all forms of mise.toml" do
    ['ruby = "3.4.1"', "'ruby' = '3.4.1'", 'ruby = { version = "3.4.1" }', 'ruby = ["3.4.1", "3.3.1"]'].each do |line|
      with_project("Gemfile" => "", "mise.toml" => "[tools]\n#{line}\n") do |dir|
        parser = described_class.new(File.join(dir, "Gemfile"))

        expect(parser.pinned_rubies).to eq("3.4.1" => ["mise.toml"]), line
        expect(parser.ruby_line(File.join(dir, "mise.toml"), "3.4.1")).to eq(2)
      end
    end
  end

  it "names the declared and locked gems that RubyGems.org does not serve" do
    lock = <<~LOCK
      GEM
        remote: https://rubygems.org/
        specs:
          rack (3.0.0)

      GEM
        remote: https://gems.example.com/
        specs:
          internal (1.0.0)
            internal-core
          internal-core (1.0.0)

      PLATFORMS
        ruby

      DEPENDENCIES
        internal!
        rack
    LOCK
    gemfile = %(source "https://rubygems.org"\ngem "rack"\nsource("https://gems.example.com") { gem "internal" }\n)
    with_project("Gemfile" => gemfile, "Gemfile.lock" => lock) do |dir|
      parser = described_class.new(File.join(dir, "Gemfile"))

      expect(parser.unpublished_gems).to contain_exactly("internal", "internal-core")
    end
  end

  it "knows them without a lockfile, too" do
    unpublished = ->(gemfile) { with_project("Gemfile" => gemfile) { |dir| described_class.new(File.join(dir, "Gemfile")).unpublished_gems } }
    block = %(source("https://gems.example.com") { gem "internal" }\n)

    expect(unpublished.call(%(source "https://rubygems.org"\ngem "rack"\n#{block}))).to eq(["internal"])
    expect(unpublished.call(%(source "https://gems.example.com"\ngem "internal"\nsource("https://rubygems.org") { gem "rack" }\n))).to eq(["internal"])
    expect(unpublished.call(%(source "https://rubygems.org"\ngit("https://example.com/a.git") { gem "forked" }\ngem "rack"\n))).to eq(["forked"])
    expect(unpublished.call(%(gem "rack"\n))).to eq([])
    # Bundler cannot tell here, so any of them may be private.
    expect(unpublished.call(%(gem "rack"\nsource("https://gems.example.com") do\n  gem "internal"\nend\nraise "x"\n))).to include("internal")
    expect(unpublished.call(%(source "https://\#{HOST}"\ngem "internal"\n))).to eq(["internal"])
    expect(unpublished.call(%(source "https://rubygems.org"\ngem "rack"\nraise "x"\n))).to eq([])
  end

  it "reads what it can of a Gemfile that Bundler cannot evaluate" do
    entries = ->(gemfile) { with_project("Gemfile" => gemfile) { |dir| described_class.new(File.join(dir, "Gemfile")).parse.map { |entry| [entry.name, entry.groups] } } }

    expect(entries.call(%(group :development,\n      :test do\n  gem "one"\nend\ngem "two"\nraise "x"\n))).to eq([["one", %i[development test]], ["two", []]])
    # The quote that is not closed hides none of the lines after it.
    expect(entries.call(%(gem "one"\ngem 'two\ngem "three"\n)).map(&:first)).to include("one", "three")
  end

  it "treats mirrors of RubyGems.org like RubyGems.org" do
    published = lambda do |remote|
      lock = "GEM\n  remote: #{remote}\n  specs:\n    rack (3.0.0)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  rack\n"
      with_project("Gemfile" => %(source "#{remote}"\ngem "rack"\n), "Gemfile.lock" => lock) do |dir|
        described_class.new(File.join(dir, "Gemfile")).unpublished_gems.empty?
      end
    end

    mirrors = %w[https://rubygems.org/ https://user:key@index.rubygems.org/ https://gem.coop/ https://beta.gem.coop/cooldown/]
    others = %w[https://gem.coop/@acme/ https://beta.gem.coop/other/ https://rubygems.org.example.com/ https://rubygems.org:key@example.com/]
    expect(mirrors.map(&published)).to all(be(true))
    expect(others.map(&published)).to all(be(false))
  end

  it "reads gems.rb with gems.locked when there is no Gemfile" do
    lock = "GEM\n  remote: https://rubygems.org/\n  specs:\n    rack (3.0.0)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  rack\n"
    with_project("gems.rb" => %(source "https://rubygems.org"\ngem "rack"\n), "gems.locked" => lock) do |dir|
      config = Dir.chdir(dir) { GemXray::Config.load }
      parser = described_class.new(config.gemfile_path)

      expect(File.basename(config.lockfile_path)).to eq("gems.locked")
      expect(parser.parse.map(&:name)).to eq(["rack"])
      expect(parser.resolved_version("rack").to_s).to eq("3.0.0")
    end
  end

  it "matches conditional declarations by version and remembers the branches that were not taken" do
    gemfile = <<~RUBY
      source "https://rubygems.org"
      if ENV["GEMXRAY_SPEC_NEXT"]
        gem "rack", "~> 3.0", require: "next"
      else
        gem "rack", "~> 2.0", ">= 2.0.1", require: "current"
      end
    RUBY
    with_project("Gemfile" => gemfile) do |dir|
      entries = described_class.new(File.join(dir, "Gemfile")).parse

      expect(entries.length).to eq(1)
      expect(entries.first).to have_attributes(line_number: 5, untaken_lines: [[3, 3]], autorequire: "current")
    end
  end

  it "finds declarations with a variable or a condition so that all of them can be removed together" do
    gemfile = <<~RUBY
      source "https://rubygems.org"
      version = "~> 3.0"
      if version == "head"
        gem "rack", git: "https://github.com/rack/rack.git"
      else
        gem "rack", version
      end
      gem "wdm" if false
      gem "rake",
          *["~> 13.0", { require: version.empty? }]
    RUBY
    with_project("Gemfile" => gemfile) do |dir|
      rack, rake = described_class.new(File.join(dir, "Gemfile")).parse

      expect(rack).to have_attributes(name: "rack", version: "~> 3.0", line_number: 6, untaken_lines: [[4, 4]], options: { platforms: [] })
      expect(rake).to have_attributes(name: "rake", version: "~> 13.0", line_number: 9, end_line: 10, autorequire: [])

      result = GemXray::Result.new(gem_name: "rack", gemfile_line: rack.line_number, gemfile_end_line: rack.end_line, untaken_lines: rack.untaken_lines)
      GemXray::Editors::GemfileEditor.new(File.join(dir, "Gemfile")).apply([result], dry_run: false, comment: false, backup: false)
      expect(File.read(File.join(dir, "Gemfile"))).not_to include('gem "rack"')
    end
  end

  it "finds unencrypted sources without revealing passwords" do
    gemfile = <<~RUBY
      source "http://rubygems.org"
      source("https://example.com")
      # source "http://disabled.test"
      gem "a", git: "git://one.test/a.git"
      gem "b", :git => 'http://me:secret@two.test/b.git'
      gem "c", source: "http://three.test/"
      gem "d", git: "https://four.test/d.git" # see http://docs.test
      git "git://five.test/e.git" do
        gem "e"
      end
    RUBY
    lockfile = "GEM\n  remote: http://rubygems.org/\n  remote: http://six.test/\n  specs:\n    a (1.0)\n"

    with_project("Gemfile" => gemfile, "Gemfile.lock" => lockfile) do |dir|
      expect(described_class.new(File.join(dir, "Gemfile")).insecure_sources).to eq(
        %w[http://rubygems.org git://one.test/a.git http://two.test/b.git http://three.test git://five.test/e.git http://six.test]
      )
    end
  end

  it "knows where the gemspec of a gem from GitHub is" do
    lockfile = <<~LOCK
      GIT
        remote: https://github.com/example/forked.git
        revision: abc123
        branch: main
        specs:
          forked (1.0)

      GIT
        remote: https://git.example.com/example/internal.git
        revision: def456
        specs:
          internal (1.0)

      GEM
        remote: https://rubygems.org/
        specs:
          rack (3.0.0)

      PLATFORMS
        ruby

      DEPENDENCIES
        forked!
        internal!
        rack
    LOCK
    with_project("Gemfile" => "", "Gemfile.lock" => lockfile) do |dir|
      parser = described_class.new(File.join(dir, "Gemfile"))

      expect(parser.github_revisions).to eq("forked" => ["example/forked", "abc123"])
    end
  end
end
