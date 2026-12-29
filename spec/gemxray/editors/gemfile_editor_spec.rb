# frozen_string_literal: true

RSpec.describe GemXray::Editors::GemfileEditor do
  it "removes matched gem lines and writes a backup" do
    with_project(sample_project_files) do |project_dir|
      gemfile_path = File.join(project_dir, "Gemfile")
      result = GemXray::Result.new(
        gem_name: "net-imap",
        gemfile_line: 5,
        reasons: [GemXray::Result::Reason.new(type: :unused, detail: "unused", severity: :danger)],
        severity: :danger
      )

      outcome = described_class.new(gemfile_path).apply([result], dry_run: false, comment: false, backup: true)

      expect(outcome.removed).to eq(["net-imap"])
      expect(File.read(gemfile_path)).not_to include('gem "net-imap"')
      expect(File.exist?("#{gemfile_path}.bak")).to eq(true)
    end
  end

  it "can leave a comment instead of deleting the line" do
    with_project(sample_project_files) do |project_dir|
      gemfile_path = File.join(project_dir, "Gemfile")
      result = GemXray::Result.new(
        gem_name: "net-imap",
        gemfile_line: 5,
        reasons: [GemXray::Result::Reason.new(type: :unused, detail: "unused", severity: :danger)],
        severity: :danger
      )

      described_class.new(gemfile_path).apply([result], dry_run: false, comment: true, backup: false)

      expect(File.read(gemfile_path)).to include("# Removed by gemxray: net-imap")
    end
  end

  it "keeps the line endings of the file and of the replaced entry when it leaves a comment" do
    with_project("Gemfile" => "") do |project_dir|
      path = File.join(project_dir, "Gemfile")
      result = GemXray::Result.new(
        gem_name: "foo",
        gemfile_line: 2,
        gemfile_end_line: 3,
        reasons: [GemXray::Result::Reason.new(type: :unused, detail: "unused", severity: :danger)],
        severity: :danger
      )

      ["\n", "\r\n"].each do |line_ending|
        File.binwrite(path, ["gem \"rails\"", "gem \"foo\",", "  \"1.0\"", ""].join(line_ending))
        described_class.new(path).apply([result], dry_run: false, comment: true, backup: false)

        expect(File.binread(path)).to eq(["gem \"rails\"", "# Removed by gemxray: foo - unused", ""].join(line_ending))
      end
    end
  end

  it "puts the comment in the place of the entry" do
    with_project("Gemfile" => %(group :test do\n  gem "alpha"\nend\ngem "beta")) do |project_dir|
      path = File.join(project_dir, "Gemfile")
      reasons = [GemXray::Result::Reason.new(type: :unused, detail: "unused", severity: :danger)]
      results = { "alpha" => 2, "beta" => 4 }.map { |name, line| GemXray::Result.new(gem_name: name, gemfile_line: line, reasons: reasons) }
      outcome = described_class.new(path).apply(results, dry_run: false, comment: true, backup: false)

      expect(File.read(path)).to eq("group :test do\n  # Removed by gemxray: alpha - unused\nend\n# Removed by gemxray: beta - unused")
      expect(outcome.preview).to include(%(-  gem "alpha"\n+  # Removed by gemxray: alpha - unused\n))
    end
  end

  it "removes multiline declarations using the full source range" do
    with_project(multiline_project_files) do |project_dir|
      gemfile_path = File.join(project_dir, "Gemfile")
      parser = GemXray::GemfileParser.new(gemfile_path)
      fancy_tool = parser.parse.find { |entry| entry.name == "fancy_tool" }
      result = GemXray::Result.new(
        gem_name: "fancy_tool",
        gemfile_line: fancy_tool.line_number,
        gemfile_end_line: fancy_tool.end_line,
        reasons: [GemXray::Result::Reason.new(type: :unused, detail: "unused", severity: :danger)],
        severity: :danger
      )

      described_class.new(gemfile_path).apply([result], dry_run: false, comment: false, backup: false)

      expect(File.read(gemfile_path)).not_to include('gem "fancy_tool"')
      expect(File.read(gemfile_path)).not_to include('github: "example/fancy_tool"')
    end
  end

  it "hides passwords in the preview, but not in the file" do
    line = %(gem "inhouse", git: "https://bot:hunter2@git.example.test/inhouse.git"\n)
    with_project("Gemfile" => line) do |dir|
      path = File.join(dir, "Gemfile")
      reason = GemXray::Result::Reason.new(type: :unused, detail: "unused", severity: :danger)
      results = [GemXray::Result.new(gem_name: "inhouse", gemfile_line: 1, reasons: [reason])]
      preview = described_class.new(path).apply(results, dry_run: true, comment: true, backup: false).preview

      expect(preview).to include("https://***@git.example.test/inhouse.git")
      expect([preview.include?("hunter2"), File.read(path)]).to eq([false, line])
    end
  end

  it "returns a preview during dry-run without mutating the file" do
    with_project(sample_project_files) do |project_dir|
      gemfile_path = File.join(project_dir, "Gemfile")
      before = File.read(gemfile_path)
      result = GemXray::Result.new(
        gem_name: "net-imap",
        gemfile_line: 5,
        gemfile_end_line: 5,
        reasons: [GemXray::Result::Reason.new(type: :unused, detail: "unused", severity: :danger)],
        severity: :danger
      )

      outcome = described_class.new(gemfile_path).apply([result], dry_run: true, comment: false, backup: false)

      expect(outcome.preview).to include("@@ Gemfile:5-5 net-imap @@")
      expect(outcome.preview).to include('-gem "net-imap"')
      expect(File.read(gemfile_path)).to eq(before)
    end
  end

  it "removes an entry whose name is on the line after the parenthesis" do
    with_project("Gemfile" => %(gem(\n  "alpha",\n  "~> 1.0"\n)\ngem "beta"\n)) do |project_dir|
      path = File.join(project_dir, "Gemfile")
      result = GemXray::Result.new(gem_name: "alpha", gemfile_line: 1, gemfile_end_line: 4, reasons: [], severity: :danger)

      expect(described_class.new(path).apply([result], dry_run: false, comment: false).removed).to eq(["alpha"])
      expect(File.read(path)).to eq(%(gem "beta"\n))
    end
  end

  it "removes conditions without entries, and blocks in a single line" do
    edit = lambda do |source, *names|
      with_project("Gemfile" => source) do |dir|
        results = names.map do |name|
          lines = source.lines.each_index.select { |index| source.lines[index].include?(%("#{name}")) }
          GemXray::Result.new(gem_name: name, gemfile_line: lines.first + 1, gemfile_path: File.join(dir, "Gemfile"), untaken_lines: lines.drop(1).map { |index| [index + 1, index + 1] }, reasons: [], severity: :danger)
        end
        outcome = described_class.new(File.join(dir, "Gemfile")).apply(results, dry_run: false, comment: false, backup: false)
        [File.read(File.join(dir, "Gemfile")), outcome.skipped]
      end
    end
    condition = %(gem "a"\nif RUBY_VERSION > "3"\n  gem "b"\nelse\n  gem "c"\nend\n)

    expect(edit.call(condition, "b", "c")).to eq([%(gem "a"\n), []])
    expect(edit.call(condition, "c")).to eq([%(gem "a"\nif RUBY_VERSION > "3"\n  gem "b"\nend\n), []])
    expect(edit.call(condition, "b")).to eq([%(gem "a"\nif RUBY_VERSION > "3"\nelse\n  gem "c"\nend\n), []])
    expect(edit.call(%(gem "a"\nif (v = "1")\n  gem "b"\nend\ngem "c", v\ngem "d"\n), "b", "d")).to eq([%(gem "a"\nif (v = "1")\n  gem "b"\nend\ngem "c", v\n), ["b"]])
    expect(edit.call(%(gem "a"\ngroup(:test) { gem "b", require: { a: 1 }.empty? }\nplatforms(:mri) { gem("c") }\n), "b", "c")).to eq([%(gem "a"\n), []])
    expect(edit.call(%(gem "a"\ngroup(:test) { gem "b" } # for { }\ngroup(:test) { gem "c" } # tests\n), "b", "c")).to eq([%(gem "a"\ngroup(:test) { gem "b" } # for { }\n), ["b"]])
    [%(  if ENV["GEMXRAY_NOPE"] then gem "z" end\n), %(  if ENV["GEMXRAY_NOPE"]; gem "z" end\n)].each do |line|
      expect(edit.call(%(group :test do\n#{line}  gem "b"\nend\n), "b")).to eq([%(group :test do\n#{line}end\n), []])
    end
    expect(edit.call(%(if true\n  gem "a"\nelse gem "z"\n  gem "b"\nend\n), "b")).to eq([%(if true\n  gem "a"\nelse gem "z"\nend\n), []])
    expect(edit.call(%(gem "a"\ngroup(:test) { gem "b"; gem "c" }\n), "a", "b")).to eq([%(group(:test) { gem "b"; gem "c" }\n), ["b"]])
  end

  it "changes nothing if that would affect other gems" do
    {
      %(gem "alpha", (v = "1.0")\ngem "beta", v\n) => /affect other gems;/,
      %(gem "alpha", path: (@a = "a")\ngem "beta", path: (@a || "b")\n) => /affect other gems: beta;/,
      %(gem "alpha", require: (@a = "a")\ngem "beta", require: @a || "b"\n) => /affect other gems: beta;/,
      %(names = []\ngem "alpha", **(names << "beta") && {}\ngem "gamma"\nnames.each { |name| gem name }\n) => /affect other gems: beta;/
    }.each do |source, message|
      with_project("Gemfile" => source) do |project_dir|
        path = File.join(project_dir, "Gemfile")
        result = GemXray::Result.new(gem_name: "alpha", gemfile_line: source.lines.index { |line| line.include?("alpha") } + 1, reasons: [], severity: :danger)

        [true, false].each do |dry_run|
          expect { described_class.new(path).apply([result], dry_run: dry_run, comment: false) }.to raise_error(GemXray::Error, message)
        end
        expect(File.read(path)).to eq(source)
        expect(Dir.children(project_dir)).to eq(["Gemfile"])
      end
    end
  end

  it "leaves out only the entries that cannot be removed safely" do
    with_project("Gemfile" => %(gem "alpha", (v = "1.0")\ngem "beta", v\ngem "gamma"\ngem "delta"\n)) do |project_dir|
      path = File.join(project_dir, "Gemfile")
      results = { "alpha" => 1, "gamma" => 3, "delta" => 4 }.map do |name, line|
        GemXray::Result.new(gem_name: name, gemfile_line: line, reasons: [], severity: :danger)
      end

      expect(described_class.new(path).apply(results, dry_run: false, comment: false)).to have_attributes(removed: %w[gamma delta], skipped: ["alpha"])
      expect(File.read(path)).to eq(%(gem "alpha", (v = "1.0")\ngem "beta", v\n))
      expect(File.read("#{path}.bak")).to include("gamma")
    end
  end

  it "checks the other gems of an evaluated file as well" do
    with_project("app/Gemfile" => %(eval_gemfile "extra/a.rb"\n), "app/extra/a.rb" => %(gem "alpha", (@v = "1.0")\ngem "beta", @v\ngem "gamma"\n)) do |dir|
      path = "#{dir}/app/extra/a.rb"
      remove = lambda do |name, line|
        result = GemXray::Result.new(gem_name: name, gemfile_line: line, gemfile_path: path, reasons: [], severity: :danger)
        described_class.new("#{dir}/app/Gemfile").apply([result], dry_run: false, comment: false, backup: false).removed
      end

      expect { remove.call("alpha", 1) }.to raise_error(GemXray::Error, /a\.rb was not changed, because that would affect other gems: beta;/)
      expect(remove.call("gamma", 3)).to eq(["gamma"])
      expect(File.read(path)).to eq(%(gem "alpha", (@v = "1.0")\ngem "beta", @v\n))
    end
  end

  it "leaves a gem alone that a file outside of the project declares, too, but not one that a gemspec needs for development" do
    gemspec = %(Gem::Specification.new { |spec| spec.name = "own"; spec.version = "1.0.0"; spec.add_development_dependency "beta" }\n)
    files = { "app/Gemfile" => %(gemspec\neval_gemfile "../shared.rb"\ngem "alpha"\ngem "beta"\n), "app/own.gemspec" => gemspec, "shared.rb" => %(gem "alpha"\n) }
    with_project(files) do |dir|
      path = "#{dir}/app/Gemfile"
      allow(Bundler.ui).to receive(:warn)
      apply = lambda do |*entries|
        results = entries.map { |name, line| GemXray::Result.new(gem_name: name, gemfile_line: line, gemfile_path: path, reasons: [], severity: :danger) }
        described_class.new(path).apply(results, dry_run: false, comment: false, backup: false)
      end

      expect { apply.call(["alpha", 3]) }.to raise_error(GemXray::Error, /Gemfile was not changed, because another entry for alpha would stay;/)
      expect(apply.call(["alpha", 3], ["beta", 4])).to have_attributes(removed: ["beta"], skipped: ["alpha"])
      expect(File.read(path)).to eq(%(gemspec\neval_gemfile "../shared.rb"\ngem "alpha"\n))
    end
  end

  it "leaves a gem alone that another line declares under a condition" do
    source = <<~GEMFILE
      gem "alpha"
      if ENV["GEMXRAY_NOPE"] then gem "alpha", "~> 1.0" end
      # gem "beta"
      note = <<~TEXT
        Do not add gem "beta" again.
      TEXT
      gem "beta" # not gem "beta"
      =begin
      gem "beta"
      =end
      gem "gamma"
      __END__
      gem "beta"
    GEMFILE
    with_project("Gemfile" => source) do |dir|
      path = File.join(dir, "Gemfile")
      results = { "alpha" => 1, "beta" => 7 }.map { |name, line| GemXray::Result.new(gem_name: name, gemfile_line: line, reasons: [], severity: :danger) }
      outcome = described_class.new(path).apply(results, dry_run: false, comment: false, backup: false)

      expect(outcome).to have_attributes(removed: ["beta"], skipped: ["alpha"])
      expect(File.read(path)).to eq(source.sub(%(gem "beta" # not gem "beta"\n), ""))
    end
  end

  it "removes an entry after a byte order mark" do
    with_project("Gemfile" => %(\uFEFFgem "foo",\n  "1.0"\ngem "rake"\n)) do |project_dir|
      path = File.join(project_dir, "Gemfile")
      entry = GemXray::GemfileParser.new(path).parse.first
      result = GemXray::Result.new(gem_name: "foo", gemfile_line: entry.line_number, gemfile_end_line: entry.end_line, severity: :danger,
                                   reasons: [GemXray::Result::Reason.new(type: :unused, detail: "unused", severity: :danger)])

      expect(described_class.new(path).apply([result], dry_run: false, comment: false, backup: false).removed).to eq(["foo"])
      expect(File.read(path, encoding: "utf-8")).to eq(%(gem "rake"\n))
    end
  end

  it "copes with text that is not UTF-8" do
    source = %(# caf\xE9\ngroup :test do\n  # caf\xE9\n  gem "alpha" # caf\xE9\nend\n\ngem "beta"\n# caf\xE9\n).b
    with_project({}) do |dir|
      path = File.join(dir, "Gemfile")
      File.binwrite(path, source)
      result = GemXray::Result.new(gem_name: "alpha", gemfile_line: 4, reasons: [], severity: :danger)
      apply = ->(comment) { described_class.new(path).apply([result], dry_run: false, comment: comment, backup: false).removed }

      expect(described_class.new(path)).to be_removable(result)
      expect(apply.call(false)).to eq(["alpha"])
      expect(File.binread(path)).to eq(%(# caf\xE9\n\ngem "beta"\n# caf\xE9\n).b)
      File.binwrite(path, source)
      expect(apply.call(true)).to eq(["alpha"])
      expect(File.binread(path)).to include("  # Removed by gemxray: alpha - \nend\n".b)
    end
  end

  it "changes nothing if the result would not be valid Ruby" do
    source = %(true &&\n  gem("alpha")\ngem "beta"\n)
    with_project("Gemfile" => source) do |project_dir|
      path = File.join(project_dir, "Gemfile")
      result = GemXray::Result.new(gem_name: "alpha", gemfile_line: 2, reasons: [], severity: :danger)

      expect { described_class.new(path).apply([result], dry_run: false, comment: false) }
        .to raise_error(GemXray::Error, /Gemfile was not changed, because it would no longer be valid Ruby/)
      expect(File.read(path)).to eq(source)
      expect(File.exist?("#{path}.bak")).to be(false)
    end
  end

  it "removes entries written with parentheses" do
    with_project("Gemfile" => %(gem("foo", "1.0")\ngem "bar"\n)) do |project_dir|
      path = File.join(project_dir, "Gemfile")
      result = GemXray::Result.new(gem_name: "foo", gemfile_line: 1)

      outcome = described_class.new(path).apply([result], dry_run: false, comment: false)

      expect(outcome.removed).to eq(["foo"])
      expect(File.read(path)).to eq(%(gem "bar"\n))
    end
  end

  it "removes blocks that held nothing else, but keeps blocks that still have entries" do
    gemfile = <<~RUBY
      gem "rails"

      group :test do # tests
        platforms :mri do
          gem "alone"
        end # mri
      end

      group :development do
        gem "gone"
        gem "kept"
      end
    RUBY
    with_project("Gemfile" => gemfile) do |project_dir|
      path = File.join(project_dir, "Gemfile")
      results = [GemXray::Result.new(gem_name: "alone", gemfile_line: 5), GemXray::Result.new(gem_name: "gone", gemfile_line: 10)]

      described_class.new(path).apply(results, dry_run: false, comment: false)

      expect(File.read(path)).to eq(<<~RUBY)
        gem "rails"

        group :development do
          gem "kept"
        end
      RUBY
    end
  end

  it "removes comments that described only the removed entries" do
    gemfile = <<~RUBY
      source "https://rubygems.org"

      # Networking
      # for old Rubies
      gem "gone_a"
      gem "gone_b"

      # Tools
      gem "gone_c"
      gem "kept_a"
      # Only for gone_d
      gem "gone_d"

      # gem "disabled"
      gem "gone_e"

      group :test do
        # Browser
        gem "gone_f"
      end

      # rubocop:disable Bundler/OrderedGems
      gem "gone_g"
    RUBY
    with_project("Gemfile" => gemfile) do |project_dir|
      path = File.join(project_dir, "Gemfile")
      results = GemXray::GemfileParser.new(path).parse.select { |entry| entry.name.start_with?("gone") }.map do |entry|
        GemXray::Result.new(gem_name: entry.name, gemfile_line: entry.line_number, gemfile_end_line: entry.end_line, reasons: [], severity: :danger)
      end

      described_class.new(path).apply(results, dry_run: false, comment: false, backup: false)

      expect(File.read(path)).to eq(<<~RUBY)
        source "https://rubygems.org"

        # Tools
        gem "kept_a"

        # gem "disabled"

        # rubocop:disable Bundler/OrderedGems
      RUBY
    end
  end

  it "removes the comment and the block of an entry at the start of the file" do
    [%(# Tools\ngem "alpha"\n\n), %(group :test do\n  gem "alpha"\nend\n)].each do |start|
      with_project("Gemfile" => %(#{start}gem "beta"\n# The end\n)) do |project_dir|
        path = File.join(project_dir, "Gemfile")
        result = GemXray::Result.new(gem_name: "alpha", gemfile_line: 2, reasons: [])

        described_class.new(path).apply([result], dry_run: false, comment: false, backup: false)

        expect(File.read(path).lstrip).to eq(%(gem "beta"\n# The end\n))
      end
    end
  end

  it "runs bundle install for the edited file and outside of the current bundle" do
    allow(Open3).to receive(:capture3) do |environment, *command, **options|
      expect(environment).to eq("BUNDLE_GEMFILE" => File.expand_path("/project/Gemfile.next"))
      expect(command).to eq(%w[bundle install])
      expect(options).to eq(chdir: File.expand_path("/project"))
      expect(ENV.fetch("RUBYOPT", "")).not_to include("bundler/setup")
      ["done", "", instance_double(Process::Status, success?: true)]
    end

    expect(described_class.new("/project/Gemfile.next").bundle_install!).to eq("done")
  end

  it "shows why bundle install failed" do
    status = instance_double(Process::Status, success?: false)
    { ["Resolving\n", "no network\n"] => "no network", ["no such gem\n", "\n"] => "no such gem" }.each do |(stdout, stderr), reason|
      allow(Open3).to receive(:capture3).and_return([stdout, stderr, status])

      expect { described_class.new("/project/Gemfile").bundle_install! }.to raise_error(GemXray::Error, "bundle install failed: #{reason}")
    end
  end
end
