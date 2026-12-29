# frozen_string_literal: true

RSpec.describe GemXray::UsageFinder do
  let(:gemfile) do
    <<~RUBY
      gem "alpha"
      gem "beta"
      gem "rake"
      gem "gamma", group: :jekyll_plugins
      gem "delta"
      gem "sass-rails"
    RUBY
  end
  let(:lock) do
    <<~LOCK
      GEM
        remote: https://rubygems.org/
        specs:
          alpha (1.0.0)
          beta (1.0.0)
            alpha
            omega (>= 1)
          delta (1.0.0)
            alpha (~> 1.0)
          gamma (1.0.0)
          omega (1.0.0)
          rake (13.0.0)
          sass-rails (6.0.0)

      PLATFORMS
        ruby

      DEPENDENCIES
        alpha
        beta
        delta
        gamma
        rake
        sass-rails
    LOCK
  end

  # Runs "gemxray why" in a project with these files.
  def why(*arguments, status: 0, **files)
    out = StringIO.new
    err = StringIO.new
    with_project({ "Gemfile" => gemfile, "Gemfile.lock" => lock }.merge(files.transform_keys(&:to_s))) do |dir|
      Dir.chdir(dir) { expect(GemXray::CLI.start(["why", *arguments], out: out, err: err)).to eq(status) }
    end
    status.zero? ? out.string.lines.map(&:chomp) : err.string.lines.first.chomp
  end

  it "shows the first line of each file that uses the gem, and tests last" do
    files = {
      "lib/a.rb": "# require \"alpha\"\nputs 1\n  require \"alpha\" # \e[31m\nrequire \"alpha\"\n",
      "app/b.rb": "Alpha.run\n", "spec/a_spec.rb": "Alpha.run\n", "lib/c.rb": "puts 1\n"
    }

    expect(why("alpha", **files)).to eq([
      "alpha is declared in Gemfile:1", "Used by the code:",
      "  app/b.rb:1: Alpha.run", %(  lib/a.rb:3: require "alpha" #  [31m), "  spec/a_spec.rb:1: Alpha.run",
      "Needed by: beta, delta (~> 1.0)"
    ])
  end

  it "shows the line with the name when it takes two lines to use the gem" do
    expect(why("delta", "a.rb": "puts 1\n%w[alpha delta].each do |name|\n  puts name\n  require name\nend\n")).to include("  a.rb:2: %w[alpha delta].each do |name|")
    expect(why("delta", "a.rb": "names.each { |name| require name }\nputs 1\nnames = %w[alpha delta]\n")).to include("  a.rb:3: names = %w[alpha delta]")
  end

  it "does not list all files of a gem that is used everywhere" do
    lines = why("alpha", **(10..40).to_h { |number| [:"lib/a#{number}.rb", "Alpha.run\n"] })

    expect(lines[2..-2]).to eq([*(10..19).map { |number| "  lib/a#{number}.rb:1: Alpha.run" }, "  and other files"])
    expect(why("alpha", **(10..19).to_h { |number| [:"lib/a#{number}.rb", "Alpha.run\n"] })[2..-2]).to eq(lines[2..-3])
  end

  it "shortens long lines" do
    line = "Alpha.run(#{'1' * 89})"

    expect(why("alpha", "a.rb": "#{line}\n", "b.rb": "#{line}#\n")).to include("  a.rb:1: #{line}", "  b.rb:1: #{line}...")
  end

  it "finds settings and other files as well" do
    expect(why("delta", ".github/workflows/ci.yml": "run: |\n  bundle exec delta\n")).to include(%r{\A  .github/workflows/ci.yml:2: bundle exec delta})
    expect(why("delta", "config/delta.yml": "a: 1\n")).to include("  config/delta.yml")
    expect(why("sass-rails", "app/assets/a.scss": "a {}\n")).to include("  app/assets/a.scss")
    expect(why("delta", "app.gemspec": %(spec.add_dependency "delta"\n))).to include(%(  app.gemspec:1: spec.add_dependency "delta"))
  end

  it "finds where the assets of a gem are loaded" do
    allow_any_instance_of(GemXray::GemMetadataResolver).to receive(:assets_of) { |_resolver, name| name == "delta" ? ["delta/picker"] : [] }
    files = { "app/assets/application.js": "//= require jquery\n//= require delta/picker\n", "app/assets/other.css": "a {}\n", "a.rb": "puts 1\n" }

    expect(why("delta", **files)).to eq(["delta is declared in Gemfile:5", "Used by the code:", "  app/assets/application.js:2: //= require delta/picker"])
  end

  it "tells that production installs a gem that only development needs" do
    lock = "GEM\n  specs:\n    brakeman (1.0.0)\n    paint (1.0.0)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  brakeman\n  paint\n"
    files = { Gemfile: %(gem "paint"\ngem "brakeman"\n), "Gemfile.lock": lock, "config.ru": "run App\n", "test/app_test.rb": "Paint.new\n" }
    stub_installed_gems({ "paint" => { "paint.rb" => "module Paint\nend\n" }, "brakeman" => { "brakeman.rb" => "module Brakeman\nend\n" } })

    expect(why("paint", **files)).to eq(
      ["paint is declared in Gemfile:1", "Used by the code:", "  test/app_test.rb:1: Paint.new",
       "In the wrong group: only the tests use it, but production installs it as well"]
    )
    expect(why("paint", **files, "app.rb": "Paint.new\n")).not_to include(/wrong group/)
    expect(why("brakeman", **files)).to include("In the wrong group: it is a tool for development, but production installs it as well")
  end

  it "names the gemspec that declares a gem, and what unused says about it" do
    gemspec = %(Gem::Specification.new do |spec|\n  spec.name = "tidy"\n  spec.version = "1.0.0"\n  spec.add_dependency "paint"\nend\n)
    lock = "PATH\n  remote: .\n  specs:\n    tidy (1.0.0)\n      paint\n\nGEM\n  specs:\n    paint (1.0.0)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  tidy!\n"
    files = { Gemfile: "gemspec\n", "Gemfile.lock": lock, "tidy.gemspec": gemspec }
    stub_installed_gems({ "paint" => { "paint.rb" => "module Paint\nend\n" } })

    expect(why("paint", **files, "lib/tidy.rb": "def tidy = 1\n")).to eq(
      ["paint is declared in tidy.gemspec:4",
       "Unused: tidy.gemspec declares it, but no require or constant reference was found in the scanned code", "Needed by: tidy"]
    )
    expect(why("paint", **files, "lib/tidy.rb": "def tidy = Paint\n")).to include("  lib/tidy.rb:1: def tidy = Paint")
  end

  it "does not show passwords" do
    url = "postgres://shop:hunter2@db/shop"
    files = { Gemfile: %(gem "pg"\n), "Gemfile.lock": "", ".env": "DATABASE_URL=#{url}\n", "db.rb": %(Sequel.connect("#{url}")\n) }
    [[], ["--format", "json"]].each do |options|
      output = why("pg", *options, **files).join("\n")

      expect(output).to include("DATABASE_URL=...", "postgres://***@db/shop")
      expect(output).not_to include("hunter2")
    end
  end

  it "prints the same as data for other tools" do
    json = ->(*arguments, **files) { JSON.parse(why(*arguments, "--format", "json", **files).join("\n")) }
    many = (10..40).to_h { |number| [:"lib/a#{number}.rb", "Alpha.run('\xFF')\n"] }

    data = json.call("alpha", **many)
    expect(data).to include("gem_name" => "alpha", "installed_through" => nil, "more_usages" => true, "finding" => nil, "ignored" => false, "warnings" => [/could not be downloaded/])
    expect(data["gemfile_locations"]).to match([{ "path" => end_with("/Gemfile"), "line" => 1, "end_line" => 1 }])
    expect(data["usages"].length).to eq(10)
    expect(data["usages"].first).to match("path" => end_with("/lib/a10.rb"), "line" => 1, "text" => start_with("Alpha.run("))

    expect(json.call("rake", Rakefile: "task :a\n")).to include("reason" => /tool for development/, "usages" => [include("line" => nil, "text" => nil)])
    expect(json.call("beta", "a.rb": "puts 1\n")).to include("usages" => [], "finding" => include("gem_name" => "beta", "severity" => be_a(String)))
    expect(json.call("omega")).to include("installed_through" => %w[beta omega], "needed_by" => [{ "gem_name" => "beta", "requirement" => be_a(String) }])
    expect(YAML.safe_load(why("omega", "--format", "yaml").join("\n"))).to eq(json.call("omega"))
  end

  it "tells why a gem counts as used without any code" do
    expect(why("rake")).to include("Not reported as unused, because gemxray knows it as a tool for development, which the code does not have to mention.")
    expect(why("rake", Rakefile: "task :a\n")).to include(/\ANot reported/, "Used by the code:", "  Rakefile")
    expect(why("gamma")).to include("Not reported as unused, because Jekyll and Nanoc load all gems of its group.")
    expect(why("bootsnap", Gemfile: %(gem "bootsnap"\n), "Gemfile.lock": lock.gsub("alpha", "bootsnap"))).to include(
      "Not reported as unused, because it does its work as soon as Bundler or Rails loads it, so the code does not have to mention it."
    )
  end

  it "shows what unused reports, and that the settings hide it" do
    expect(why("beta", "a.rb": "puts 1\n")).to match(["beta is declared in Gemfile:2", /\AUnused: no require or constant reference was found/])
    hidden = "The settings or a comment in the Gemfile keep it from being reported as unused."
    expect(why("beta", "a.rb": "puts 1\n", ".gemxray.yml": "whitelist: [beta]\n")).to eq(["beta is declared in Gemfile:2", "Your code does not use it.", hidden])
    expect(why("beta", "a.rb": "puts 1\n", Gemfile: gemfile.sub(%("beta"), %("beta" # gemxray:ignore unused)))).to include(/\AUnused:/, hidden)
  end

  it "accepts gems that others install" do
    expect(why("omega", "a.rb": "puts 1\n")).to eq(["omega is installed through beta -> omega", "Your code does not use it.", "Needed by: beta (>= 1)"])
    expect(why("omega", "a.rb": "Omega.run\n")).to include("  a.rb:1: Omega.run")
    # That Rails loads it does not mean that the code uses it.
    expect(why("bootsnap", "a.rb": "puts 1\n", "Gemfile.lock": lock.gsub("omega", "bootsnap"))).to include("Your code does not use it.")
  end

  it "names all entries of the gem" do
    entries = %(if ENV["NONE"]\n  gem "alpha", "~> 1"\nelse\n  gem "alpha"\nend\ngem "alpha", group: :test\n)

    expect(why("alpha", Gemfile: entries).first).to eq("alpha is declared in Gemfile:4, Gemfile:2, Gemfile:6")
  end

  it "shows what is left of a gem that is no longer in the bundle, without asking RubyGems.org about it" do
    code = "class A\n  devise :recoverable\nend\n"
    expect(why("devise", "app/a.rb": code)).to eq(["devise is not in the bundle", "The code still seems to use it:", "  app/a.rb:2: devise :recoverable"])
    expect(GemXray::GemMetadataResolver).to receive(:new).with(hash_including(unpublished: ["octokit"])).and_call_original
    expect(why("octokit", "a.rb": "Octokit.x\n").last).to eq("  a.rb:1: Octokit.x")
    allow(GemXray::GemMetadataResolver).to receive(:new).and_call_original
    expect(why("devise", "a.rb": "# devise\n", status: 1)).to eq("Error: devise is not in the bundle")
    expect(JSON.parse(why("octokit", "--format", "json", "a.rb": "Octokit.x\n").join)).to include("in_bundle" => false, "gemfile_locations" => [])
  end

  it "explains wrong names" do
    expect(why("alhpa", status: 1)).to eq("Error: alhpa is not in the bundle (did you mean alpha?)")
    expect(why("bundler", status: 1)).to end_with("The lockfile names its version below BUNDLED WITH")
    expect(why(status: 1)).to eq("Error: name a gem, such as: gemxray why rack")
    expect(why("alpha", "beta", status: 1)).to eq("Error: unexpected argument: beta")
  end
end
