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

  it "compares the lines when an earlier Gemfile cannot be evaluated" do
    with_project("Gemfile" => "unknown_method\ngem 'a'\n") do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, {})
      commit(dir, "Gemfile" => "gem 'a'\ngem 'b'\n")

      expect(changed_since(dir, "HEAD^1").names).to eq(["b"])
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

  it "explains that the revision is unknown" do
    with_project("Gemfile" => "") do |dir|
      git(dir, "init", "-b", "main")
      commit(dir, {})

      expect { changed_since(dir, "nope") }.to raise_error(GemXray::Error, /cannot compare with nope: .*nope.*shallow clone/)
    end
  end
end
