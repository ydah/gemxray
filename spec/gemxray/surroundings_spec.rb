# frozen_string_literal: true

# Lines that look like the start or the end of something else must not hide the gems after them.
RSpec.describe "Confusing lines around a gem" do
  one_line = <<~'LINES'.lines(chomp: true)
    a = "100%!"
    a = "%w["
    a = '%{'
    a = "it's %w("
    a = %q(it's "x)
    a = "<<~SQL"
    a = /["'%w\[]/
    # it's a "comment %w[
    # group :none do
    # gem "old"
    a = ?"
    a = ?'
    a = "http://x/#y"
    a = "#{1}% [x"
    a = 10 % 3
    a = "}"
    a = '{' # do
    a = "end"
    a = /do$/
    a = "zip -r a b"
    a = [1].map { |b| b }
    a = if true then 1 else 2 end
  LINES
  confusing_lines = one_line + [
    "a = <<~T\n  # no comment\n  it's %w[ here\nT", "a = <<~T\n  gem 'inner'\n  group :none do\n  end\nT", "=begin\ndon't %w[ \"\ngroup :none do\n=end",
    "a = %w[\n  gem\n  end\n]", "a = {\n  b: 1 }"
  ]

  it "does not hide a use of the gem" do
    uses = [
      %(require "ox"), "require %(ox)", %(["ox", "jwt"].each { |name| require name }), "%w[jwt ox].each { |name| require name }", "%i[ox jwt].each { |name| require name.to_s }",
      "'jwt ox'.split.each { |name| require name }", "'English ox 2captcha'.split.each { |name| require name }", "<<-NAMES.split.each { |name| require name }\n  English\n  ox (old)\n  ox\nNAMES", "<<~NAMES.split.each { |name| require name }\n  jwt\n  ox\nNAMES", "{ ox: 1 }.each_key { |name| require name.to_s }",
      %(autoload :Ox, "ox"), "`ruby -rox a.rb`", %(sh %(ruby -e '["ox"].each { |name| require name }')), %(system("bundle", "exec", "ox")), %(Gem.loaded_specs["ox"]),
      "x = Ox.parse(a)", %(<<~T\n  # \#{Ox.parse(a)}\nT)
    ]
    with_project("Gemfile" => "") do |dir|
      missed = uses.product(confusing_lines).map { |use, line| "#{line}\n#{use}\n#{line}\n" }.reject do |code|
        File.write(File.join(dir, "a.rb"), code)
        snapshot = GemXray::CodeScanner.new(build_config(dir)).scan
        snapshot.require_used?(["ox"]) || snapshot.mentioned?("ox") || snapshot.constant_used?(["Ox"])
      end
      expect(missed).to be_empty, missed.first(3).join("\n---\n")
    end
  end

  # Without its evaluation, a Gemfile is read line by line.
  it "does not change the group of a gem in the Gemfile" do
    blocks = [%w[do end], ["do |a|", "end"], %w[{ }]]
    with_project({}) do |dir|
      gemfile = File.join(dir, "Gemfile")
      blocks.product(confusing_lines).each do |(first, last), line|
        code = %(#{line}\ngem "one"\ngroup(:test) #{first}\n#{line}\n  gem "two"\n#{line}\n  %w[\n    five\n  ].each do |name|\n    puts name if false\n  end\n  gem "three", platforms: %i[\n    mri\n  ]\n#{last}\n#{line}\ngem "four"\n)
        File.write(gemfile, code)
        dsl = Bundler::Dsl.new.tap { |bundler| bundler.eval_gemfile(gemfile) }
        entries = GemXray::GemfileSourceParser.new(gemfile).parse
        expect(entries.map { |entry| [entry.name, entry.groups.empty? ? [:default] : entry.groups] }).to eq(dsl.dependencies.map { |gem| [gem.name, gem.groups] }), code
      end
    end
  end
end
