# frozen_string_literal: true

RSpec.describe GemXray::Analyzers::MissingAnalyzer do
  def scan(files, **options)
    with_project({ "Gemfile" => %(source "https://rubygems.org"\ngem "rack"\n), "Gemfile.lock" => lockfile }.merge(files)) do |dir|
      GemXray::Scanner.new(build_config(dir, only: ["missing"], ruby_version: "3.4", **options)).run.results
    end
  end

  def lockfile(*gems)
    <<~LOCK
      GEM
        remote: https://rubygems.org/
        specs:
      #{['rack (3.0.0)', *gems].map { |spec| "    #{spec}" }.join("\n")}

      PLATFORMS
        ruby

      DEPENDENCIES
        rack
    LOCK
  end

  it "reports a required bundled gem that is not locked" do
    result = scan({ "lib/export.rb" => %(require "csv"\n) }).first

    expect(result).to have_attributes(gem_name: "csv", severity: :warning, cleanup_candidate?: false)
    expect(result.reasons.first.detail).to include("lib/export.rb", "Ruby 3.4")
    expect(result.suggestion).to include("adding gem \"csv\"")
  end

  it "knows the line of the code" do
    lines = lambda do |code, path = "a.rb"|
      scan({ path => code }).map { |result| [File.basename(result.reasons.first.place.path), result.reasons.first.place.line] }
    end

    expect(lines.call(%(# csv: require "csv"\nclass CsvFile\nend\nrequire "csv"\n))).to eq([["a.rb", 4]])
    expect(lines.call(%(CSVFile.parse\nMy::CSV.parse\n  ::CSV.parse(data)\n))).to eq([["a.rb", 3]])
    expect(lines.call("%p\n  = CSV.parse(data)\n", "a.html.haml")).to eq([["a.html.haml", 2]])
  end

  it "needs a lockfile that fits the Gemfile, even if both have no gems" do
    code = { "a.rb" => %(require "csv"\n) }
    empty = "GEM\n  specs:\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n"

    expect(scan(code.merge("Gemfile" => "", "Gemfile.lock" => empty)).map(&:gem_name)).to eq(["csv"])
    expect(scan(code.merge("Gemfile.lock" => empty))).to be_empty
  end

  it "does not suggest a gem that the Gemfile already has, but not yet the lockfile" do
    code = { "a.rb" => %(require "csv"\nrequire "base64"\n) }

    expect(scan(code.merge("Gemfile" => %(gem "rack"\ngem "csv"\n))).map(&:gem_name)).to eq(["base64"])
    expect(scan(code.merge("Gemfile" => %(gem "rack"\ngem "csv" if ENV["NEVER_SET"]\n))).map(&:gem_name)).to contain_exactly("csv", "base64")
  end

  it "recognizes features whose paths differ from the gem name" do
    files = { "lib/mail.rb" => %(require "net/smtp"\nrequire "bigdecimal/util"\nrequire "kconv"\n) }

    expect(scan(files).map(&:gem_name)).to contain_exactly("net-smtp", "bigdecimal", "nkf")
  end

  it "reads calls of autoload" do
    stub_installed_gems("csv" => { "csv.rb" => "" })
    names = ->(code, **files) { scan({ "lib/export.rb" => "#{code}\n" }.merge(files)).map(&:gem_name) }

    expect(names.call(%(autoload :CSV, "csv"))).to eq(["csv"])
    expect(names.call(%(module Export\n  autoload(:SMTP, "net/smtp") if true\nend))).to eq(["net-smtp"])
    expect(names.call(%(autoload :CSV, "export/csv"\nautoload :Table, File.join(__dir__, "csv")))).to be_empty
    expect(names.call(%(# autoload :CSV, "csv"\nputs 'autoload :CSV, "csv"'))).to be_empty
    expect(names.call(%(autoload :CSV, "csv"), "lib/csv.rb" => "")).to be_empty
  end

  it "reports libraries that the gemspec of the project has to declare" do
    lock = lambda do |*dependencies|
      <<~LOCK
        PATH
          remote: .
          specs:
            tidy (1.0.0)
        #{dependencies.map { |name| "      #{name}" }.join("\n")}

        GEM
          remote: https://rubygems.org/
          specs:
            csv (3.3.0)
            rake (13.0.0)
            table (1.0.0)
              csv

        PLATFORMS
          ruby

        DEPENDENCIES
          csv
          rake
          tidy!
      LOCK
    end
    files = { "tidy.gemspec" => %(Gem::Specification.new { |spec| spec.name = "tidy"; spec.version = "1.0.0" }\n), "Gemfile" => "gemspec\ngem \"csv\"\n" }
    results = ->(code, *dependencies, path: "lib/tidy.rb", **options) { scan(files.merge(path => code, "Gemfile.lock" => lock.call(*dependencies)), **options) }

    expect(results.call(%(require "csv"\n)).first).to have_attributes(
      gem_name: "csv", suggestion: 'Consider adding the dependency "csv" to tidy.gemspec, because those who install your gem need it, too',
      reasons: [have_attributes(detail: 'lib/tidy.rb requires "csv", which Ruby 3.4 does not include and tidy.gemspec does not declare')]
    )
    expect(results.call("CSV.parse(text)\n").first.reasons.first.detail).to eq("lib/tidy.rb uses CSV.parse, which Ruby 3.4 does not include and tidy.gemspec does not declare")
    expect(results.call("CSV.parse(text)\n").first.suggestion).to end_with('need it, too; also add require "csv" to lib/tidy.rb, which never loads it')
    expect(results.call("CSV.parse(text)\n", "csv")).to be_empty
    expect(results.call("CSV.parse(text)\n", path: "spec/tidy_spec.rb")).to be_empty
    expect(results.call(%(require "csv"\n), "csv")).to be_empty
    expect(results.call(%(require "csv"\n), "table")).to be_empty
    skipped = [{ whitelist: ["csv"] }, { overrides: { csv: { ignore: ["missing"] } } }]
    expect(skipped.flat_map { |options| results.call(%(require "csv"\n), **options) }).to be_empty
    expect(results.call(%(require "csv"\n), path: "spec/tidy_spec.rb")).to be_empty
    expect(results.call(%(begin\n  require "csv"\nrescue LoadError\nend\n))).to be_empty
    expect(results.call(%(require "rake"\n))).to be_empty
    # Ruby 4.0 still has CGI.escape.
    with_cgi = ->(code) { scan(files.merge("lib/tidy.rb" => code, "Gemfile.lock" => lock.call.gsub("csv", "cgi")), ruby_version: "4.0").map(&:gem_name) }
    expect(with_cgi.call(%(require "cgi"\nCGI.escape("a")\n))).to be_empty
    expect(with_cgi.call(%(require "cgi"\nCGI.parse("a")\n))).to eq(["cgi"])

    expect(results.call(%(require "base64"\n)).first.suggestion).to include("tidy.gemspec")
    expect(results.call(%(require "base64"\n), path: "spec/tidy_spec.rb").first.suggestion).to eq('Consider adding gem "base64" to Gemfile')
    # Bundler has no option to add a gem to another Gemfile than the closest one.
    allow(GemXray).to receive(:gemfile_option).and_return(nil)
    expect(results.call(%(require "base64"\n), path: "spec/tidy_spec.rb").first.suggestion).to eq('Consider adding gem "base64" to Gemfile (bundle add base64)')
  end

  it "looks at all files of a gem that Zeitwerk loads, except for those that the gem leaves out" do
    lock = "PATH\n  remote: .\n  specs:\n    tidy (1.0.0)\n      zeitwerk\n\nGEM\n  remote: https://rubygems.org/\n  specs:\n    paint (1.0.0)\n    " \
           "zeitwerk (2.7.0)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  paint\n  tidy!\n"
    stub_installed_gems("paint" => { "paint.rb" => "" }, "zeitwerk" => { "zeitwerk.rb" => "" })
    path = lambda do |code, file = "lib/tidy/print/color.rb"|
      gemspec = %(Gem::Specification.new { |spec| spec.name = "tidy"; spec.version = "1.0.0"; spec.add_dependency "zeitwerk" }\n)
      scan({ "Gemfile" => %(gemspec\ngem "paint"\n), "Gemfile.lock" => lock, "tidy.gemspec" => gemspec,
             "lib/tidy.rb" => %(require "zeitwerk"\n#{code}\nloader.setup\n), file => %(require "paint"\n) }).first&.reasons&.first&.detail.to_s[/\S+/]
    end
    loader = "loader = Zeitwerk::Loader.for_gem\n"

    expect(path.call(loader)).to eq("lib/tidy/print/color.rb")
    expect(path.call(%(#{loader}loader.ignore("\#{__dir__}/tidy/other.rb", "\#{__dir__}/tidy/pri")))).to eq("lib/tidy/print/color.rb")
    expect(path.call(loader, "lib/other.rb")).to be_nil
    expect(path.call("# #{loader}")).to be_nil
    expect(path.call(%(#{loader}loader.ignore("\#{__dir__}/tidy/print")))).to be_nil
    expect(path.call(%(#{loader}loader.do_not_eager_load "\#{__dir__}/tidy/other", "\#{__dir__}/tidy/print/color.rb"))).to be_nil
    expect(path.call(%(#{loader}loader.ignore("\#{__dir__}/tidy/*/color.rb")))).to be_nil
    expect(path.call("#{loader}loader.ignore(optional_files)")).to be_nil
  end

  it "does not guess whose code it is if a directory has several gems" do
    lock = "PATH\n  remote: .\n  specs:\n    tidy (1.0.0)\n\nGEM\n  remote: https://rubygems.org/\n  specs:\n    csv (3.3.0)\n\n" \
           "PLATFORMS\n  ruby\n\nDEPENDENCIES\n  csv\n  tidy!\n"
    gemspec = ->(name) { %(Gem::Specification.new { |spec| spec.name = "#{name}"; spec.version = "1.0.0" }\n) }
    files = { "Gemfile" => %(gemspec name: "tidy"\ngem "csv"\n), "Gemfile.lock" => lock, "tidy.gemspec" => gemspec.call("tidy"), "lib/tidy.rb" => %(require "csv"\n) }

    expect(scan(files).map(&:gem_name)).to eq(["csv"])
    expect(scan(files.merge("tidy-rails.gemspec" => gemspec.call("tidy-rails")))).to be_empty
  end

  it "looks at the commands of a gem and at what they always load" do
    lock = "PATH\n  remote: .\n  specs:\n    tidy (1.0.0)\n\nGEM\n  remote: https://rubygems.org/\n  specs:\n    csv (3.3.0)\n    paint (1.0.0)\n\n" \
           "PLATFORMS\n  ruby\n\nDEPENDENCIES\n  csv\n  paint\n  tidy!\n"
    stub_installed_gems("csv" => { "csv.rb" => "" }, "paint" => { "paint.rb" => "" })
    found = lambda do |files, directory: "exe"|
      gemspec = %(Gem::Specification.new { |spec| spec.name = "tidy"; spec.version = "1.0.0"; spec.bindir = "#{directory}"; spec.executables = ["tidy"] }\n)
      scan({ "Gemfile" => %(gemspec\ngem "csv"\ngem "paint"\n), "Gemfile.lock" => lock, "tidy.gemspec" => gemspec, "lib/tidy.rb" => "" }.merge(files))
        .to_h { |result| [result.gem_name, result.reasons.first.detail[/\S+/]] }
    end
    start = "#!/usr/bin/env ruby\n"

    expect(found.call({ "exe/tidy" => %(#{start}require "csv"\nrequire "paint"\n) })).to eq("csv" => "exe/tidy", "paint" => "exe/tidy")
    expect(found.call({ "exe/tidy" => "#{start}CSV.parse(text)\n" })).to eq("csv" => "exe/tidy")
    expect(found.call({ "bin/tidy" => %(#{start}require "tidy/cli"\n), "lib/tidy/cli.rb" => %(require "paint"\n) }, directory: "bin")).to eq("paint" => "lib/tidy/cli.rb")
    expect(found.call({ "bin/console" => %(#{start}require "csv"\nrequire "paint"\n), "exe/tidy" => %(#{start}begin\n  require "csv"\nrescue LoadError\nend\n) })).to be_empty
  end

  it "looks at all files of a gem that extends the namespace of another one" do
    lock = "PATH\n  remote: .\n  specs:\n    net-tidy (1.0.0)\n      zeitwerk\n\nGEM\n  remote: https://rubygems.org/\n  specs:\n    paint (1.0.0)\n    " \
           "zeitwerk (2.7.0)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  net-tidy!\n  paint\n"
    stub_installed_gems("paint" => { "paint.rb" => "" }, "zeitwerk" => { "zeitwerk.rb" => "" })
    results = scan({ "Gemfile" => %(gemspec\ngem "paint"\n), "Gemfile.lock" => lock,
                     "net-tidy.gemspec" => %(Gem::Specification.new { |spec| spec.name = "net-tidy"; spec.version = "1.0.0"; spec.add_dependency "zeitwerk" }\n),
                     "lib/net-tidy.rb" => %(require_relative "net/tidy"\n), "lib/net/tidy/color.rb" => %(require "paint"\n),
                     "lib/net/tidy.rb" => %(require "zeitwerk"\nmodule Net\n  module Tidy\n  end\nend\nZeitwerk::Loader.for_gem_extension(Net).setup\n) })

    expect(results.map { |result| [result.gem_name, result.reasons.first.detail[/\S+/]] }).to eq([["paint", "lib/net/tidy/color.rb"]])
  end

  it "looks at each gem that the Gemfile loads from a directory" do
    lock = <<~LOCK
      PATH
        remote: cli
        specs:
          tidy-cli (1.0.0)
            tidy

      PATH
        remote: core
        specs:
          tidy (1.0.0)
            web

      GEM
        remote: https://rubygems.org/
        specs:
          csv (3.3.0)
          paint (1.0.0)
          web (1.0.0)

      PLATFORMS
        ruby

      DEPENDENCIES
        csv
        paint
        tidy!
        tidy-cli!
    LOCK
    gemspec = lambda do |name, dependency|
      %(Gem::Specification.new { |spec| spec.name = "#{name}"; spec.version = "1.0.0"; spec.files = Dir["lib/**/*.rb"]; spec.add_dependency "#{dependency}" }\n)
    end
    stub_installed_gems("paint" => { "paint.rb" => "" }, "web" => { "web.rb" => "" })
    files = { "Gemfile" => %(gemspec path: "core"\ngemspec path: "cli"\ngem "csv"\ngem "paint"\n), "Gemfile.lock" => lock,
              "core/tidy.gemspec" => gemspec.call("tidy", "web"), "cli/tidy-cli.gemspec" => gemspec.call("tidy-cli", "tidy") }
    details = ->(code) { scan(files.merge(code)).to_h { |result| [result.gem_name, result.reasons.map(&:detail)] } }

    expect(details.call("core/lib/tidy.rb" => %(require "web"\n), "cli/lib/tidy/cli.rb" => %(require "tidy"\nrequire "web"\n))).to be_empty
    expect(details.call("core/lib/tidy.rb" => %(require "csv"\n), "cli/lib/tidy/cli.rb" => %(require "csv"\nrequire "paint"\n))).to eq(
      "csv" => ["core/lib/tidy.rb", "cli/lib/tidy/cli.rb"].zip(["core/tidy.gemspec", "cli/tidy-cli.gemspec"]).map do |path, file|
        %(#{path} requires "csv", which Ruby 3.4 does not include and #{file} does not declare)
      end,
      "paint" => ['cli/lib/tidy/cli.rb requires "paint", which only the Gemfile installs and cli/tidy-cli.gemspec does not declare']
    )
    expect(details.call("cli/spec/cli_spec.rb" => %(require "csv"\nrequire "paint"\n), "lib/tidy.rb" => %(require "paint"\n))).to be_empty
  end

  it "reports gems that the code of a gem always loads, but its gemspec does not declare" do
    stub_installed_gems("web" => { "web.rb" => "" }, "table" => { "table.rb" => "" }, "text" => { "text.rb" => "", "shared.rb" => "" }, "tool" => { "tool.rb" => "", "shared.rb" => "" })
    lock = <<~LOCK
      PATH
        remote: .
        specs:
          tidy-cli (1.0.0)
            table

      GEM
        remote: https://rubygems.org/
        specs:
          table (1.0.0)
            text
          text (1.0.0)
          tool (1.0.0)
          web (1.0.0)

      PLATFORMS
        ruby

      DEPENDENCIES
        tidy-cli!
        tool
        web
    LOCK
    files = { "tidy-cli.gemspec" => %(Gem::Specification.new { |spec| spec.name = "tidy-cli"; spec.version = "1.0.0" }\n),
              "Gemfile" => "gemspec\ngem \"tool\"\ngem \"web\"\n", "Gemfile.lock" => lock }
    details = ->(code, others = {}) { scan(files.merge("lib/tidy/cli.rb" => "#{code}\n", **others)).map { |result| result.reasons.first.detail } }
    detail = ->(path) { %(#{path} requires "web", which only the Gemfile installs and tidy-cli.gemspec does not declare) }

    expect(details.call(%(require "web"))).to eq([detail.call("lib/tidy/cli.rb")])
    view = { "lib/tidy/view.rb" => %(require("web") # views\n) }
    [
      'require_relative "view"', 'require "tidy/view"', %(module Tidy\n  class CLI\n    require_relative "view"\n  end\nend),
      %(require "tidy/none" if defined?(Rails)\ndef self.none = (return 1)\nrequire "tidy/view")
    ].each { |code| expect(details.call(code, view)).to eq([detail.call("lib/tidy/view.rb")]) }
    [
      %(require "tidy/view" if defined?(Web)), %(def self.view\n  require "tidy/view"\nend), %(if ENV["VIEW"]\n  require_relative "view"\nend),
      %(return unless defined?(Web)\nrequire "tidy/view"), %(module Tidy\n  require "tidy/view"\nrescue LoadError\nend), %(require "tidy/\#{name}"), %(puts "view")
    ].each { |code| expect(details.call(code, view)).to be_empty, code }
    skipped = [{ whitelist: ["web"] }, { overrides: { web: { ignore: ["missing"] } } }]
    expect(skipped.flat_map { |options| scan(files.merge("lib/tidy/cli.rb" => %(require "web"\n)), **options) }).to be_empty
    # The lockfile does not have it yet.
    declared = files.fetch("tidy-cli.gemspec").sub(" }", %(; spec.add_dependency "web" }))
    expect(details.call(%(require "web"), "tidy-cli.gemspec" => declared)).to be_empty
    expect(details.call(%(require "web"), "tidy-cli.gemspec" => declared.sub("add_", "add_development_"))).to eq([detail.call("lib/tidy/cli.rb")])
    # Web will install tool.
    expect(details.call(%(require "tool"), "tidy-cli.gemspec" => declared, "Gemfile.lock" => lock.sub("web (1.0.0)\n", "web (1.0.0)\n      tool\n"))).to be_empty
    # Text comes with table, and both text and tool have the last one.
    expect(details.call(%(require "json"\nrequire "table"\nrequire "text"\nrequire "shared"))).to be_empty
    expect(details.call("", "lib/tidy/web.rb" => %(require "web"\n), "spec/a_spec.rb" => %(require "web"\n))).to be_empty
    expect(details.call(%(def web\n  require "web"\nend))).to be_empty
    expect(details.call(%(begin\nrequire "web"\nrescue LoadError\nend))).to be_empty
    expect(details.call(%(# require "web"\nTEXT = <<~RUBY\nrequire "web"\nRUBY))).to be_empty
  end

  it "only looks at files that the gemspec publishes" do
    lock = "PATH\n  remote: .\n  specs:\n    tidy (1.0.0)\n\nGEM\n  specs:\n    csv (3.3.0)\n\nDEPENDENCIES\n  csv\n  tidy!\n"
    paths = lambda do |files|
      gemspec = %(Gem::Specification.new { |spec| spec.name = "tidy"; spec.version = "1.0.0"; spec.files = #{files} }\n)
      code = %w[lib/tidy.rb lib/tasks/data.rake].to_h { |path| [path, %(require "csv"\n)] }
      sources = [code, code.except("lib/tidy.rb")]
      sources.map { |source| scan({ "Gemfile" => %(gemspec\ngem "csv"\n), "Gemfile.lock" => lock, "tidy.gemspec" => gemspec, **source }).map { |result| result.reasons.first.detail[/\S+/] } }
    end

    expect(paths.call('Dir["lib/**/*.rb"] + ["README.md"]')).to eq([["lib/tidy.rb"], []])
    expect(paths.call('Dir["lib/**/*"]').last).to eq(["lib/tasks/data.rake"])
    expect(paths.call("[]").last).to eq(["lib/tasks/data.rake"])
  end

  it "does not follow what a gem loads into files that it does not publish or that Ruby cannot read" do
    lock = "PATH\n  remote: .\n  specs:\n    tidy (1.0.0)\n\nGEM\n  remote: https://rubygems.org/\n  specs:\n    paint (1.0.0)\n\n" \
           "PLATFORMS\n  ruby\n\nDEPENDENCIES\n  paint\n  tidy!\n"
    stub_installed_gems("paint" => { "paint.rb" => "" })
    results = lambda do |published, code|
      gemspec = %(Gem::Specification.new { |spec| spec.name = "tidy"; spec.version = "1.0.0"; spec.files = #{published} }\n)
      scan({ "Gemfile" => %(gemspec\ngem "paint"\n), "Gemfile.lock" => lock, "tidy.gemspec" => gemspec,
             "lib/tidy.rb" => %(require "tidy/color"\n), "lib/tidy/color.rb" => code }).map(&:gem_name)
    end

    expect(results.call(%w[lib/tidy.rb lib/tidy/color.rb], %(require "paint"\n))).to eq(["paint"])
    expect(results.call(%w[lib/tidy.rb], %(require "paint"\n))).to be_empty
    expect(results.call(%w[lib/tidy.rb lib/tidy/color.rb], %(# The encoding: is chosen below\nrequire "paint"\n))).to be_empty
  end

  it "tells to require a library that Bundler does not load" do
    suggestion = ->(files) { scan({ "Gemfile" => %(gem "rack"\n), "Gemfile.lock" => lockfile, "app/a.rb" => "CSV.parse(text)\n" }.merge(files)).first.suggestion }

    expect(suggestion.call({})).to eq('Consider adding gem "csv" to Gemfile; also add require "csv" to app/a.rb, which never loads it')
    expect(suggestion.call("app/a.rb" => "", "app/a.erb" => "<%= CSV.generate_line(row) %>\n")).to end_with('; also add require "csv" to your code, which never loads it')
    expect(scan({ "Gemfile" => %(gem "rack"\n), "Gemfile.lock" => lockfile, "app/a.rb" => %(require "cgi"\nCGI.parse("a")\n) }, ruby_version: "4.0").first.suggestion)
      .to eq('Consider adding gem "cgi" to Gemfile')
    expect(suggestion.call("config/application.rb" => "Bundler.require(*Rails.groups)\n")).to eq('Consider adding gem "csv" to Gemfile')
  end

  it "names the gemspec of a component that the Gemfile uses" do
    lock = "PATH\n  remote: parts/bill\n  specs:\n    bill (1.0.0)\n\n#{lockfile}  bill!\n"
    suggestion = lambda do |directory|
      files = { "Gemfile" => %(gem "bill", path: "parts/bill"\ngem "rack"\n), "Gemfile.lock" => lock, "#{directory}/lib/code.rb" => %(require "csv"\n) }
      gemspecs = %w[bill other].to_h { |name| ["parts/#{name}/#{name}.gemspec", %(Gem::Specification.new { |spec| spec.name = "#{name}"; spec.version = "1.0.0" }\n)] }
      scan(files.merge(gemspecs)).first.suggestion
    end

    expect(suggestion.call("parts/bill")).to eq('Consider adding the dependency "csv" to parts/bill/bill.gemspec')
    expect(suggestion.call("parts/other")).to eq('Consider adding gem "csv" to Gemfile')
    expect(suggestion.call("app")).to eq('Consider adding gem "csv" to Gemfile')
  end

  it "leaves out features of other gems with a similar name" do
    stub_installed_gems("csv" => { "csv.rb" => "", "csv/table.rb" => "" })

    expect(scan({ "lib/export.rb" => %(require "csv/extra"\n) })).to be_empty
    expect(scan({ "lib/export.rb" => %(require "csv/table"\n) }).map(&:gem_name)).to eq(["csv"])
  end

  it "depends on the Ruby version" do
    expect(scan({ "lib/export.rb" => %(require "csv"\n) }, ruby_version: "3.3")).to be_empty
  end

  it "accepts gems that are locked, whitelisted, optional, or provided by the project" do
    code = { "lib/export.rb" => %(require "csv"\n) }

    expect(scan(code.merge("Gemfile.lock" => lockfile("csv (3.3.0)")))).to be_empty
    expect(scan(code, whitelist: ["csv"])).to be_empty
    expect(scan({ "lib/export.rb" => %(begin\n  require "csv"\nrescue LoadError\nend\n) })).to be_empty
    expect(scan({ "lib/export.rb" => %(if RUBY_VERSION < "3.4"\n  require "csv"\nend\n) })).to be_empty
    expect(scan({ "lib/generators/export/templates/export.rb" => %(require "csv"\n) })).to be_empty
    expect(scan({ "lib/export.rb" => %(require "observer"\n), "lib/observer.rb" => "" })).to be_empty
    expect(scan({ "lib/export.rb" => %(require_relative "csv"\n) })).to be_empty
  end

  it "ignores source code in strings but reads parenthesized calls" do
    expect(scan({ "spec/fixture_spec.rb" => %(CODE = <<~RUBY\n  require "csv"\nRUBY\n) })).to be_empty
    expect(scan({ "lib/export.rb" => %(require("csv")\n) }).map(&:gem_name)).to eq(["csv"])
  end

  it "leaves out scripts that are run directly" do
    expect(scan({ "extra/tool.rb" => %(#!/usr/bin/env ruby\nrequire "getoptlong"\n) })).to be_empty
  end

  it "reports code that needs a gem that Ruby no longer ships" do
    code = { "lib/upload.rb" => %(require "net/ftp"\n) }
    detail = ->(version) { scan(code, ruby_version: version).first.reasons.first.detail }

    expect(detail.call("4.0")).to include('requires "net/ftp", which Ruby 4.0 only bundles as a gem')
    expect(detail.call("4.1")).to include('requires "net/ftp", which Ruby 4.1 no longer includes')
  end

  it "reports code that needs the part of cgi that Ruby 4.0 dropped" do
    code = { "lib/query.rb" => %(module Query\n  def self.read(text) = CGI.parse(text)\nend\n) }

    result = scan(code, ruby_version: "4.0").first
    expect(result).to have_attributes(gem_name: "cgi", severity: :warning)
    expect(result.reasons.first.detail).to eq("lib/query.rb uses CGI.parse, which Ruby 4.0 no longer includes and Gemfile.lock does not contain")

    expect(scan(code)).to be_empty
    expect(scan(code.merge("Gemfile.lock" => lockfile("cgi (0.5.0)")), ruby_version: "4.0")).to be_empty
    expect(scan(code, ruby_version: "4.0", whitelist: ["cgi"])).to be_empty
    expect(scan({ ".github/scripts/a.rb" => "CGI.parse(text)\n" }, ruby_version: "4.0")).to be_empty
    escape = { "lib/query.rb" => %(require "cgi"\n# CGI.parse(text)\nCGI.escape("a")\nCGI.parser\nMyCGI.parse\n) }
    expect(scan(escape, ruby_version: "4.0")).to be_empty
    ['"#{CGI.parse(text)}"', 'call("#{name}", CGI.parse(text))', "::CGI.parse(text)"].each do |line|
      expect(scan({ "lib/query.rb" => "query = #{line}\n" }, ruby_version: "4.0").map(&:gem_name)).to eq(["cgi"]), line
    end
    expect(scan({ "lib/query.rb" => "CGI.escape(text)\nMy::CGI.parse(text) # CGI.parse\n" }, ruby_version: "4.0")).to be_empty
    fixture = %(code = "CGI.parse(text)"\nother = <<~CODE\n  CGI.new\nCODE\n)
    expect(scan({ "spec/query_spec.rb" => fixture }, ruby_version: "4.0")).to be_empty
    expect(scan({ "spec/query_spec.rb" => %(#{fixture}CGI.pretty("<a>")\n) }, ruby_version: "4.0").first.reasons.first.detail)
      .to include("uses CGI.pretty")
  end

  it "reports calls of libraries that the project never requires" do
    detail = ->(files, version = "4.0") { scan(files, ruby_version: version).flat_map { |result| result.reasons.map(&:detail) } }

    expect(detail.call("app/a.rb" => "OpenStruct.new(a: 1)\n"))
      .to eq(["app/a.rb uses OpenStruct.new, which Ruby 4.0 only bundles as a gem and Gemfile.lock does not contain"])
    expect(detail.call({ "app/a.rb" => "OpenStruct.new(a: 1)\n" }, "3.4")).to be_empty
    [
      "CSV.generate { |csv| csv << row }", "x = BigDecimal('1')", "::Base64.strict_encode64(a)", "Benchmark.realtime { x }", "PStore.new(a)", "Logger.new($stdout)"
    ].each { |code| expect(detail.call("app/a.rb" => "#{code}\n").length).to eq(1), code }
    expect(detail.call("app/a.erb" => "<%= CSV.generate_line(row) %>\n").first).to start_with("app/a.erb uses CSV.generate_line,")
    expect(detail.call("app/a.html.haml" => "%p= CSV.generate_line(row)\n").first).to start_with("app/a.html.haml uses CSV.generate_line,")
    expect(detail.call("app/a.html.slim" => "p = CSV.generate_line(row)\n").first).to start_with("app/a.html.slim uses CSV.generate_line,")
    [
      "# CSV.parse(a)", "x = 'CSV.parse(a)'", "My::CSV.parse(a)", "CSV.parse(a) if defined?(CSV)", "#!/usr/bin/env ruby\nCSV.parse(a)", "class CSV; end\nCSV.parse(a)",
      "class Logger; end\nLogger.new", "CSV_OPTIONS.parse(a)", "BigDecimal", "Base64.name"
    ].each { |code| expect(detail.call("app/a.rb" => "#{code}\n")).to be_empty, code }
    expect(detail.call("app/a.rb" => "CSV.parse(a)\n", "Gemfile.lock" => lockfile("csv (3.3.5)"))).to be_empty
  end

  it "accepts calls that are only text, or whose library is optional or belongs to a gem" do
    [
      { "a.gemspec" => %(s.summary = "A replacement for OpenStruct.new"\n) },
      { "lib/tasks/a.rake" => %(puts "Use CSV.parse(a)"\n) },
      { "app/a.html.erb" => "<code>CSV.parse(text)</code>\n" },
      { "app/a.rb" => "=begin\nOpenStruct.new\n=end\n" },
      { "app/a.rb" => "NKF.nkf('-w', text)\n" },
      { "lib/a.rb" => %(begin\n  require "csv"\nrescue LoadError\n  CSV_MISSING = true\nend\n), "lib/b.rb" => "CSV.parse(a) unless CSV_MISSING\n" },
      { "lib/a.rb" => "module SemanticLogger\n  LOG = Logger.new\nend\n", "Gemfile.lock" => lockfile("semantic_logger (4.16.1)") }
    ].each { |files| expect(scan(files, ruby_version: "4.0")).to be_empty, files.inspect }
    expect(scan({ "lib/tasks/a.rake" => "CSV.parse(a)\n" }, ruby_version: "4.0").length).to eq(1)
  end

  it "reads files with invalid bytes and passes over those with an unknown encoding" do
    code = %(require "csv"\nCGI.parse(text)\n)

    expect(scan({ "lib/a.rb" => "caf\xE9 = 1\n#{code}" }, ruby_version: "4.0").map(&:gem_name)).to contain_exactly("csv", "cgi")
    expect(scan({ "lib/a.rb" => "# encoding: utf8\n#{code}" }, ruby_version: "4.0")).to be_empty
  end

  it "stays silent without a lockfile" do
    with_project("Gemfile" => "", "lib/export.rb" => %(require "csv"\n)) do |dir|
      expect(GemXray::Scanner.new(build_config(dir, only: ["missing"], ruby_version: "3.4")).run.results).to be_empty
    end
  end

  describe "gems that need a library which another Ruby only bundles" do
    def needs(gems, index: {}, project_ruby: "4.0", lock: nil, **options)
      stub_installed_gems({ "rack" => { "rack.rb" => "" } }.merge(gems))
      allow(GemXray::HttpClient).to receive(:new).and_return(http = FakeHttp.new(index.transform_keys { |name| "https://index.rubygems.org/info/#{name}" }))
      allow(http).to receive_messages(close: nil, failure_messages: [])
      scan({ "Gemfile.lock" => lockfile(*gems.keys.map { |name| "#{name} (1.0.0)" }, *lock) }, ruby_version: project_ruby, **options)
        .map { |result| [result.gem_name, result.reasons.first.detail, result.suggestion] }
    end

    it "names the gems, and the version that installs the library" do
      index = { "tokens" => "1.0.0 |checksum:a\n1.1.0 |checksum:b\n1.2.0 base64:>= 0|checksum:c\n1.3.0 base64:>= 0|checksum:d\n" }
      tokens = { "tokens.rb" => %(module Tokens\nend\nrequire "tokens/codec"\n), "tokens/codec.rb" => %(require "base64"\n) }
      expect(needs({ "tokens" => tokens }, index: index)).to eq(
        [["base64", "tokens 1.0.0 requires it, which Ruby 4.0 only bundles as a gem and Gemfile.lock does not contain",
          %(Add gem "base64" to the Gemfile, or update tokens to 1.2.0, which installs it)]]
      )
      expect(needs({ "tokens" => tokens, "tables" => { "tb.rb" => %(require "base64"\n) } }, index: index)).to eq(
        [["base64", "tables 1.0.0, tokens 1.0.0 require it, which Ruby 4.0 only bundles as a gem and Gemfile.lock does not contain", %(Add gem "base64" to the Gemfile)]]
      )
      expect(needs({ "tokens" => tokens }, lock: ["base64 (0.3.0)"])).to be_empty
      expect(needs({ "tokens" => tokens }, project_ruby: "3.3")).to be_empty
      expect(needs({ "tokens" => tokens }, project_ruby: nil)).to be_empty
    end

    it "passes over what the gem does not always load" do
      ["def self.csv\n  require \"csv\"\nend\n", "begin\n  require \"csv\"\nrescue LoadError\nend\n", "require \"csv\" if defined?(Rails)\n",
       "autoload :Export, \"tables/export\"\n", "require \"csv/more\"\n"].each do |code|
        expect(needs({ "tables" => { "tables.rb" => code, "tables/export.rb" => %(require "csv"\n) } })).to be_empty, code
      end
    end

    it "treats Rails as one, whose new version another check covers" do
      files = { "active_support.rb" => "", "active_support/notifications/fanout.rb" => %(require "mutex_m"\n) }
      gems = { "activesupport" => files, "actionpack" => { "action_pack.rb" => "", "action_dispatch/routing.rb" => %(require "mutex_m"\n) } }
      index = { "activesupport" => "1.0.0 |checksum:a\n1.0.1 mutex_m:>= 0|checksum:b\n1.0.2 mutex_m:>= 0|checksum:c\n", "rails" => "1.0.0 |checksum:d\n1.0.2 |checksum:e\n" }
      expect(needs(gems, index: index).map { |_name, *texts| texts }).to eq(
        [["activesupport 1.0.0 requires it, which Ruby 4.0 only bundles as a gem and Gemfile.lock does not contain",
          %(Add gem "mutex_m" to the Gemfile, or update Rails to 1.0.2, which installs it)]]
      )
      expect(needs(gems, index: index, rails_version: "8.0")).to be_empty
    end
  end

  describe "gems that only another gem installs" do
    def scan(code, gemfile: %(gem "octokit"\n), files: {}, ruby_version: "3.4")
      stub_installed_gems("faraday" => { "faraday.rb" => "module Faraday\nend\n", "faraday/adapter.rb" => "" }, "octokit" => { "octokit.rb" => "module Octokit\nend\n" },
                          "octokit-core" => { "octokit/core.rb" => "" }, "redis-client" => { "redis_client.rb" => "" })
      lock = "GEM\n  remote: https://rubygems.org/\n  specs:\n    faraday (1.0.0)\n    json (2.0.0)\n    octokit (1.0.0)\n      faraday\n      json\n      octokit-core\n      " \
             "rack\n    octokit-core (1.0.0)\n      redis-client\n    rack (1.0.0)\n    redis-client (1.0.0)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  octokit\n"
      with_project({ "Gemfile" => gemfile, "Gemfile.lock" => lock, "lib/client.rb" => code }.merge(files)) do |dir|
        GemXray::Scanner.new(build_config(dir, only: ["missing"], ruby_version: ruby_version)).run.results
      end
    end

    it "suggests to list them if the code requires them" do
      results = scan(%(require "faraday"\nrequire "redis_client"\n))

      expect(results.map { |result| [result.gem_name, result.severity] }).to eq([["faraday", :info], ["redis-client", :info]])
      expect(results.map { |result| result.reasons.first.detail }).to eq(
        ['lib/client.rb requires "faraday", which the Gemfile does not list (installed through octokit -> faraday)',
         'lib/client.rb requires "redis_client", which the Gemfile does not list (installed through octokit -> octokit-core -> redis-client)']
      )
      expect(results.first.suggestion).to eq('Consider adding gem "faraday" to Gemfile, so that your code still works if octokit no longer needs it')
      expect(scan(%(require "faraday/adapter"\n)).map(&:gem_name)).to eq(["faraday"])
    end

    it "accepts gems that are listed, optional, or part of what the Gemfile lists, and files of the project" do
      expect(scan(%(require "octokit/core"\nrequire "json"\nrequire "rack"\nrequire "faraday/unknown"\n))).to be_empty
      expect(scan(%(require "faraday"\n), gemfile: %(gem "octokit"\ngem "faraday"\n))).to be_empty
      expect(scan(%(begin\n  require "faraday"\nrescue LoadError\nend\n))).to be_empty
      expect(scan(%(require "faraday"\n), files: { "app/faraday.rb" => "" })).to be_empty
      expect(scan(%(#!/usr/bin/env ruby\nrequire "faraday"\n))).to be_empty
    end

    it "recognizes constants with the name of the gem" do
      result = scan("class Client\n  def get = Faraday.new\nend\n").first

      expect(result.reasons.first.detail).to eq("lib/client.rb uses Faraday, which the Gemfile does not list (installed through octokit -> faraday)")
      expect(scan("", files: { "app/a.rb" => "RedisClient.new" }).map(&:gem_name)).to eq(["redis-client"])
      expect(scan("Faraday.new if defined?(Faraday)")).to be_empty
      expect(scan(%(puts "Faraday"\n# Faraday.new\nOctokit.new\n))).to be_empty
      expect(scan("Faraday.new", files: { "app/clients/base.rb" => "class Faraday\nend\n" })).to be_empty
      expect(scan("", files: { "spec/client_spec.rb" => "Faraday.new", "engines/a/Gemfile" => "", "engines/a/a.rb" => "Faraday.new" })).to be_empty
    end

    it "takes Active Support and its libraries for a part of Rails" do
      lock = "GEM\n  specs:\n    activesupport (8.0.0)\n      tzinfo\n    mail (2.0.0)\n    rails (8.0.0)\n      activesupport\n      mail\n    tzinfo (2.0.0)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  rails\n"
      code = "TZInfo::Timezone.all\nActiveSupport.on_load(:x)\nMail::Address.new(1)\n"

      expect(scan(code, gemfile: %(gem "rails"\n), files: { "Gemfile.lock" => lock }).map(&:gem_name)).to eq(["mail"])
    end

    it "suggests the groups of the gem that installs them, so that production does not get them" do
      code = { "spec/a_spec.rb" => %(require "faraday"\n) }

      expect(scan("", files: code, gemfile: %(gem "octokit", group: :test\n)).first.suggestion).to start_with('Consider adding gem "faraday" to the group test in Gemfile, so')
      expect(scan("", files: code, gemfile: %(gem "octokit", group: %i[development test]\n)).first.suggestion).to include("to the groups development and test in Gemfile")
      expect(scan("", files: code, gemfile: %(gem "octokit", group: %i[default test]\n)).first.suggestion).to include("to Gemfile, so")
    end

    it "warns if production does not have the gem" do
      gemfile = %(gem "octokit", group: :test\n)
      result = scan("Faraday.new", gemfile: gemfile, files: { "spec/a_spec.rb" => %(require "faraday"\n) }).first

      expect(result.severity).to eq(:warning)
      expect(result.reasons.first.detail).to eq(
        "lib/client.rb uses Faraday, but the Gemfile only installs the gem for development and test (through octokit -> faraday), so production does not have it"
      )
      expect(result.suggestion).to eq('Add gem "faraday" to Gemfile, or use it only where it is installed')
      expect(scan("", gemfile: gemfile, files: { "spec/a_spec.rb" => %(require "faraday"\n) }).map(&:severity)).to eq([:info])
      lock = "GEM\n  specs:\n    octokit (1.0.0)\n      ostruct\n    ostruct (1.0.0)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  octokit\n"
      expect(scan("OpenStruct.new", gemfile: gemfile, files: { "Gemfile.lock" => lock }, ruby_version: "4.0").first.reasons.first.detail).to include("uses OpenStruct, but")
      expect(scan("RedisClient.new", gemfile: %(#{gemfile}gem "octokit-core", groups: %i[default test]\n)).map(&:severity)).to eq([:info])
    end

    it "does not suggest to take a private gem from RubyGems.org" do
      lock = "GEM\n  remote: https://gems.example.com/\n  specs:\n    acme (1.0.0)\n      acmebase\n    acmebase (1.0.0)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  acme!\n"
      gemfile = %(source "https://gems.example.com" do\n  gem "acme"\nend\n)
      with_project("Gemfile" => gemfile, "Gemfile.lock" => lock, "a.rb" => "Acmebase.new") do |dir|
        # Projects outside of the temporary directory have no option for the Gemfile, and get the command.
        result = Dir.chdir(dir) { GemXray::Scanner.new(build_config(dir, only: ["missing"], ruby_version: "3.4")).run.results.first }

        expect(result.suggestion).to start_with('Consider adding gem "acmebase" to Gemfile, with its own source instead of RubyGems.org, so')
      end
    end

    it "passes over directories with a gemspec or a Gemfile of their own" do
      code = %(require "faraday"\n)

      expect(scan("", files: { "engines/a/a.gemspec" => "", "engines/a/lib/a.rb" => code, "tools/b/Gemfile" => "", "tools/b/b.rb" => code })).to be_empty
      expect(scan("", files: { "engines/a/a.gemspec" => "", "engines/b.rb" => code }).map(&:gem_name)).to eq(["faraday"])
    end
  end

  describe "gems that production does not load" do
    let(:gemfile) { %(gem "rack"\ngem "cloud-disk"\ngem "cloud-queue", group: :test\ngroup(:development, :test) { gem "fetcher" }\n) }

    before do
      stub_installed_gems(
        "rack" => { "rack.rb" => "module Rack\nend\n" },
        "cloud-core" => { "cloud-core.rb" => "module Cloud\nend\n" },
        "cloud-disk" => { "cloud-disk.rb" => "module Cloud\n  module Disk\n  end\n  def fetcher_url\n  end\nend\n" },
        "cloud-queue" => { "cloud-queue.rb" => "module Cloud\n  module Queue\n  end\nend\n" },
        "fetcher" => { "fetcher.rb" => "module Fetcher\n  class Client\n  end\n  def has_fetcher\n  end\n  def fetcher_url\n  end\nend\n" }
      )
    end

    def scan_app(code, path: "app/models/item.rb", **files)
      lock = lockfile("cloud-core (1.0.0)", "cloud-disk (1.0.0)", "  cloud-core", "cloud-queue (1.0.0)", "  cloud-core", "fetcher (1.0.0)")
      scan({ "Gemfile" => gemfile, "Gemfile.lock" => lock, "app/models/other.rb" => "", path => code }.merge(files.transform_keys(&:to_s)))
    end

    it "reports them when the application uses them" do
      result = scan_app("class Item\n  def get = Fetcher.get\nend\n").first

      expect(result).to have_attributes(gem_name: "fetcher", severity: :warning, cleanup_candidate?: false)
      expect(result.reasons.first.detail).to eq(
        "app/models/item.rb uses Fetcher, but the Gemfile has the gem only for development and test, so production does not load it"
      )
      expect(scan_app("Fetcher.setup\n", path: "config/initializers/fetcher.rb").map(&:gem_name)).to eq(["fetcher"])
      expect(scan_app("Fetcher.setup\n", path: "config/environments/production.rb").map(&:gem_name)).to eq(["fetcher"])
      expect(scan_app("Fetcher.setup\n", path: "config/environments/test.rb")).to be_empty
      expect(result.suggestion).to start_with(%(Move gem "fetcher" out of the groups development and test,))
    end

    it "distinguishes gems that share a namespace" do
      expect(scan_app("Cloud::Disk.new\nCloud.logger\n")).to be_empty
      results = scan_app("Cloud::Disk.new\nCloud::Queue.new\n")
      expect(results.map(&:gem_name)).to eq(["cloud-queue"])
      expect(results.first.suggestion).to start_with(%(Move gem "cloud-queue" out of the group test,))
    end

    it "names the gem that defines a class, and not one that adds to it" do
      stub_installed_gems(
        "fetcher" => { "fetcher.rb" => "module Fetcher\n  class Client\n  end\n  def has_fetcher\n  end\nend\n" },
        "fetcher-cloud" => { "fetcher-cloud.rb" => "module Fetcher\n  class Client\n    class Cloud\n    end\n  end\n  def has_fetcher\n  end\nend\n" }
      )
      files = {
        "Gemfile": %(gem "rack"\ngroup(:test) { gem "fetcher"\ngem "fetcher-cloud" }\n),
        "Gemfile.lock": lockfile("fetcher (1.0.0)", "fetcher-cloud (1.0.0)", "  fetcher")
      }

      expect(scan_app("Fetcher::Client.new\n", **files).map(&:gem_name)).to eq(["fetcher"])
      expect(scan_app("Fetcher::Client::Cloud.new\n", **files).map(&:gem_name)).to include("fetcher-cloud")
      expect(scan_app("class Item\n  has_fetcher :a\nend\n", **files).map(&:gem_name)).to eq(["fetcher"])
    end

    it "knows the main namespace of a gem from its size if the name differs" do
      stub_installed_gems("fetcher" => { "fetcher.rb" => "module Getter\n  class Client\n  end\n  class Response\n  end\nend\nmodule Clock\n  class Zone\n  end\nend\n" })

      expect(scan_app("Getter::Client.new\n").map(&:gem_name)).to eq(["fetcher"])
      expect(scan_app("Clock::Zone.new\n")).to be_empty
    end

    it "names the constant that tells the most" do
      detail = scan_app("Fetcher::Other.new\nFetcher::Client.new\n").first.reasons.first.detail

      expect(detail).to start_with("app/models/item.rb uses Fetcher::Client, ")
    end

    it "reports calls of methods that only the gem has" do
      expect(scan_app("class Item\n  has_fetcher :a\nend\n").first.reasons.first.detail).to start_with("app/models/item.rb uses has_fetcher, but")

      [
        "class Item\n  fetcher_url :a\nend\n",
        "class Item\n  def get(has_fetcher)\n    has_fetcher\n  end\nend\n",
        "class Item\n  has_fetcher :a if Rails.env.development?\nend\n",
        "# encoding: utf8\nclass Item\n  has_fetcher :a\nend\n",
        "class Item\n  def self.has_fetcher(name) = name\n  has_fetcher :a\nend\n"
      ].each { |code| expect(scan_app(code)).to be_empty, code }
      expect(scan_app("class Item\n  has_fetcher\nend\n", path: "spec/models/item_spec.rb")).to be_empty
    end

    it "accepts code that only runs in development or checks for the gem" do
      expect(scan_app("Fetcher.get if defined?(Fetcher)\n")).to be_empty
      expect(scan_app("Fetcher.get if Rails.env.test?\n")).to be_empty
      expect(scan_app("Fetcher.get\n", path: "app/mailers/previews/item_preview.rb")).to be_empty
      expect(scan_app("Fetcher.get\n", path: "lib/tasks/item.rb")).to be_empty
      expect(scan_app("Fetcher.get\n", path: "script/item.rb")).to be_empty
      expect(scan_app("Fetcher.get\n", path: "app/components/item_component_spec.rb")).to be_empty
      expect(scan_app("Fetcher.get\n", path: "app/services/seeds/items.rb")).to be_empty
      expect(scan_app("Fetcher.get\n", path: "app/services/latest.rb").map(&:gem_name)).to eq(["fetcher"])
      expect(scan_app("puts 'Fetcher' # Fetcher\n")).to be_empty
    end

    it "does not take an attribute for a method of a gem unless it has the whole name of the gem" do
      stub_installed_gems("fetcher" => { "fetcher.rb" => "module Fetcher\nend\n" }, "cloud-queue" => { "cloud-queue.rb" => "module Cloud\n  def queue_count\n  end\n  def cloud_queue_tag\n  end\nend\n" })
      in_model = ->(code) { scan_app("class Item\n  def x\n    #{code}\n  end\nend\n").any? }
      in_view = ->(code) { scan_app("", "app/views/a.html.erb": "<%= #{code} %>\n").any? }

      ["queue_count", "queue_count if active"].each { |code| expect([in_model, in_view].map { |place| place.call(code) }).to eq([false, false]) }
      ["queue_count(1)", "queue_count :a", "queue_count { 1 }", "cloud_queue_tag"].each { |code| expect([in_model, in_view].map { |place| place.call(code) }).to eq([true, true]) }
    end

    it "names the line of the call, not one that only mentions it" do
      line = ->(path, code) { scan_app("", path => code).first.reasons.first.place.line }

      expect(line.call(:"app/views/a.html.erb", "<%# has_fetcher %>\n<p>has_fetcher</p>\n<%\n  has_fetcher :a %>\n")).to eq(4)
      expect(line.call(:"app/views/a.html.haml", "-# has_fetcher\n%p has_fetcher\n= has_fetcher\n")).to eq(3)
      expect(line.call(:"app/models/a.rb", "class A\n  X = :has_fetcher\n=begin\nhas_fetcher\n=end\n  has_fetcher\nend\n")).to eq(6)
      expect(line.call(:"app/models/a.rb", "class A\n  X = [:Fetcher, 'Fetcher']\n=begin\nFetcher\n=end\n  'é'; Fetcher.get\nend\n")).to eq(6)
    end

    it "reports helpers in views, unless another view renders them under a condition" do
      view = { "app/views/a/_logo.html.erb": "<p>\n<%= has_fetcher %>\n</p>\n" }

      result = scan_app("", "app/views/b.html.erb": "<%= render \"a/logo\" %>\n", **view).first
      expect(result.reasons.first.detail).to start_with("app/views/a/_logo.html.erb uses has_fetcher, but the Gemfile has the gem only for")
      expect(scan_app("", "app/views/b.html.erb": "<% if Rails.env.development? %>\n<%= render \"a/logo\" %>\n<% end %>\n", **view)).to be_empty
      expect(scan_app("", "app/views/b.html.erb": "<%= render layout: 'x', partial: 'logo' if Rails.env.development? %>\n", **view)).to be_empty
    end

    it "accepts gems that production installs anyway and classes of the application" do
      expect(scan_app("Fetcher.get\n", Gemfile: %(#{gemfile}gem "fetcher", group: :production\n))).to be_empty
      expect(scan_app("Fetcher.get\n", "app/services/fetcher.rb": "class Fetcher\nend\n")).to be_empty
      expect(scan_app("Fetcher = Struct.new(:url)\nFetcher.new(1)\n")).to be_empty
      expect(scan_app("Fetcher.get\n", "app.gemspec": "")).to be_empty
      expect(scan_app("Fetcher.get\n", ".gemxray.yml": "whitelist: [fetcher]\n")).to be_empty
      expect(scan_app("Fetcher.get\n", ".gemxray.yml": "overrides:\n  fetcher:\n    ignore: [missing]\n")).to be_empty
    end
  end
end
