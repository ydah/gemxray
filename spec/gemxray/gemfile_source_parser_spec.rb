# frozen_string_literal: true

RSpec.describe GemXray::GemfileSourceParser do
  describe "#parse" do
    it "parses simple gem statements" do
      with_project(
        "Gemfile" => <<~RUBY
          source "https://rubygems.org"

          gem "rails", "~> 7.1"
          gem "puma"
        RUBY
      ) do |dir|
        parser = described_class.new(File.join(dir, "Gemfile"))
        entries = parser.parse

        names = entries.map(&:name)
        expect(names).to contain_exactly("rails", "puma")

        rails = entries.find { |e| e.name == "rails" }
        expect(rails.version).to eq("~> 7.1")
        expect(rails.line_number).to eq(3)
      end
    end

    it "parses gem statements with options" do
      with_project(
        "Gemfile" => <<~RUBY
          source "https://rubygems.org"

          gem "sidekiq", require: false
          gem "pg", group: :production
        RUBY
      ) do |dir|
        parser = described_class.new(File.join(dir, "Gemfile"))
        entries = parser.parse

        sidekiq = entries.find { |e| e.name == "sidekiq" }
        expect(sidekiq.options[:require]).to eq(false)

        pg = entries.find { |e| e.name == "pg" }
        expect(pg.options[:group]).to eq(:production)
      end
    end

    it "parses gems in group blocks" do
      with_project(
        "Gemfile" => <<~RUBY
          source "https://rubygems.org"

          group :development, :test do
            gem "rspec"
            gem "rubocop"
          end
        RUBY
      ) do |dir|
        parser = described_class.new(File.join(dir, "Gemfile"))
        entries = parser.parse

        rspec = entries.find { |e| e.name == "rspec" }
        expect(rspec.groups).to eq(%i[development test])

        rubocop = entries.find { |e| e.name == "rubocop" }
        expect(rubocop.groups).to eq(%i[development test])
      end
    end

    it "parses multiline gem statements" do
      with_project(
        "Gemfile" => <<~RUBY
          source "https://rubygems.org"

          gem "mail",
            require: ["mail"],
            group: :production
        RUBY
      ) do |dir|
        parser = described_class.new(File.join(dir, "Gemfile"))
        entries = parser.parse

        mail = entries.find { |e| e.name == "mail" }
        expect(mail).not_to be_nil
        expect(mail.options[:require]).to eq(["mail"])
        expect(mail.line_number).to eq(3)
        expect(mail.end_line).to eq(5)
      end
    end

    it "leaves out lines with more than the declaration of one gem" do
      with_project("Gemfile" => <<~RUBY) do |dir|
        gem "a", v; gem "b", v
        gem "c", v and gem "d"
        gem "e"; platform_setup
        gem "f" + suffix
        gem "g", v if condition # gem "h"
        gem("i", v)
      RUBY
        entries = described_class.new(File.join(dir, "Gemfile")).parse

        expect(entries.map { |entry| [entry.name, entry.line_number] }).to eq([["g", 5], ["i", 6]])
      end
    end

    it "ignores commented-out gem lines" do
      with_project(
        "Gemfile" => <<~RUBY
          source "https://rubygems.org"

          gem "rails"
          # gem "unused"
        RUBY
      ) do |dir|
        parser = described_class.new(File.join(dir, "Gemfile"))
        entries = parser.parse

        names = entries.map(&:name)
        expect(names).to eq(["rails"])
      end
    end

    it "ignores gem lines in comment blocks and after the end of the code" do
      source = %(=begin\ngem "old"\n=end\ngem "rails"\n__END__\ngem "note"\n)
      with_project("Gemfile" => source) do |dir|
        entries = described_class.new(File.join(dir, "Gemfile")).parse

        expect(entries.map { |entry| [entry.name, entry.line_number] }).to eq([["rails", 4]])
      end
    end

    it "handles nested blocks correctly" do
      with_project(
        "Gemfile" => <<~RUBY
          source "https://rubygems.org"

          group :development do
            gem "pry"

            platforms :ruby do
              gem "byebug"
            end
          end

          gem "rails"
        RUBY
      ) do |dir|
        parser = described_class.new(File.join(dir, "Gemfile"))
        entries = parser.parse

        pry = entries.find { |e| e.name == "pry" }
        expect(pry.groups).to eq([:development])

        byebug = entries.find { |e| e.name == "byebug" }
        expect(byebug.groups).to eq([:development])

        rails = entries.find { |e| e.name == "rails" }
        expect(rails.groups).to eq([])
      end
    end

    it "captures source_line for each entry" do
      with_project(
        "Gemfile" => <<~RUBY
          source "https://rubygems.org"

          gem "rails", "~> 7.1"
        RUBY
      ) do |dir|
        parser = described_class.new(File.join(dir, "Gemfile"))
        entries = parser.parse

        rails = entries.find { |e| e.name == "rails" }
        expect(rails.source_line).to include("rails")
      end
    end

    it "parses gem with github option" do
      with_project(
        "Gemfile" => <<~RUBY
          source "https://rubygems.org"

          gem "fancy_tool",
            github: "example/fancy_tool",
            require: false
        RUBY
      ) do |dir|
        parser = described_class.new(File.join(dir, "Gemfile"))
        entries = parser.parse

        tool = entries.find { |e| e.name == "fancy_tool" }
        expect(tool).not_to be_nil
        expect(tool.options[:github]).to eq("example/fancy_tool")
        expect(tool.options[:require]).to eq(false)
      end
    end

    it "does not take a comment for the start of a block" do
      with_project("Gemfile" => %(group :test do # tests\n  gem "rack" # not sure what to do\n  gem "puma"\nend\ngem "ox"\n)) do |dir|
        entries = described_class.new(File.join(dir, "Gemfile")).parse

        expect(entries.map { |entry| [entry.name, entry.groups, entry.line_number] }).to eq([["rack", [:test], 2], ["puma", [:test], 3], ["ox", [], 5]])
      end
    end

    it "follows blocks in every form" do
      gemfile = <<~RUBY
        group :development, # both
              :test do
          version = if ENV["X"]
            "1"
          end
          options = { a: 1,
            b: 2
          }
          gem "one"
        end
        group(:lint) {
          gem "two"
        }
        platforms(:jruby) do |platform|
          gem "three"
        end
        gem "four"
      RUBY
      with_project("Gemfile" => gemfile) do |dir|
        entries = described_class.new(File.join(dir, "Gemfile")).parse

        expect(entries.map { |entry| [entry.name, entry.groups, entry.platforms, entry.line_number] })
          .to eq([["one", %i[development test], [], 9], ["two", [:lint], [], 12], ["three", [], [:jruby], 15], ["four", [], [], 17]])
      end
    end

    it "reads the gems after a merge conflict with a quote" do
      gemfile = %(gem "one"\n<<<<<<< HEAD\ngem "two", "1"\n=======\ngem "two", "2"\n>>>>>>> x's branch\ngroup :test do\n  gem "three"\nend\n)
      with_project("Gemfile" => gemfile) do |dir|
        expect(described_class.new(File.join(dir, "Gemfile")).parse.map { |entry| [entry.name, entry.groups] })
          .to eq([["one", []], ["two", []], ["two", []], ["three", [:test]]])
      end
    end

    it "leaves a group at its end, whatever blocks are within it" do
      ["  %w[\n  a\n  ].each do |name|\n  puts name\nend\n", "{\n  a: 1\n}.each {\n  puts 1\n}\n"].each do |inner|
        entries = described_class.new("Gemfile", source: %(group :test do\n#{inner}gem "one"\nend\ngem "two"\n)).parse

        expect(entries.map { |entry| [entry.name, entry.groups] }).to eq([["one", [:test]], ["two", []]]), inner
      end
    end

    it "finds the end of blocks that contain braces or have their names on several lines" do
      gemfile = <<~RUBY
        group :test do
          options = {
            require: false }
          gem "one", options
        end
        install_if(-> { x }) {
          brace = "}"
          gem "two"
        }
        group(
          :lint,
          # and
          :ci
        ) do
          gem "three"
        end
        group *%i[
          docs
        ] do
          gem "four"
        end
        platforms = [:ruby]
        gem "five"
        group :doc do
          words = %w[
            gem
            end
          ]
          text = <<~TEXT
            gem "inner"
            group :none do
          TEXT
          text = "a
          end"
          gem "six", platforms: %i[
            mri
            jruby
          ]
        end
      RUBY
      with_project("Gemfile" => gemfile) do |dir|
        expect(described_class.new(File.join(dir, "Gemfile")).parse.map { |entry| [entry.name, entry.groups, entry.conditional] })
          .to eq([["one", [:test], false], ["two", [], true], ["three", %i[lint ci], false], ["four", [:docs], false], ["five", [], false], ["six", [:doc], false]])
      end
    end
  end
end
