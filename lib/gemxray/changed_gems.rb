# frozen_string_literal: true

require "bundler"
require "fileutils"
require "open3"
require "pathname"
require "stringio"
require "tmpdir"

module GemXray
  # The gems that were added, removed, or declared differently since a Git revision, including uncommitted changes.
  # Updates to other versions do not count. Otherwise, each update would bring up findings that have been there before.
  class ChangedGems
    attr_reader :names

    def initialize(config, since)
      @config = config
      @base = common_ancestor(since)
      @names = changed_declarations | changed_in_lockfile | changed_in_gemspecs
    end

    def select(results)
      others = results.reject { |result| changed?(result) }
      results - (others - caused_by_code(others))
    end

    def changed?(result)
      names.include?(result.gem_name) || names.include?(result.provided_by)
    end

    private

    attr_reader :config, :base

    # Changes that others made on the branch in the meantime are not a part of this one.
    def common_ancestor(since)
      stdout, stderr, status = git("merge-base", since, "HEAD")
      return stdout.strip if status.success?

      reason = stderr.empty? ? "it has no common ancestor with HEAD" : stderr.lines.first.strip
      hint = " (a shallow clone may lack the commits)" unless reason.include?("not a git repository")
      raise Error, "cannot compare with #{since}: #{reason}#{hint}"
    end

    # Code brings up findings as well: the last use of a gem is gone, or a new one needs a gem that is not there.
    def caused_by_code(results)
      unused, others = results.partition { |result| result.reasons.any? { |reason| reason.type == :unused } }
      changed = changed_files("AM").map { |name| "#{Pathname(name).relative_path_from(Pathname(directory_in_repository))} " }
      missing = others.select { |result| result.reasons.any? { |reason| reason.type == :missing && reason.detail.start_with?(*changed) } }
      return missing if unused.empty?

      # All of these are unused now, so those with a use in the earlier version of the changed files have just lost it.
      still_unused = with_earlier_files { |config| Scanner.new(config).unused_names(gemfile_path: @config.gemfile_path) }
      missing + unused.reject { |result| still_unused.include?(result.gem_name) }
    end

    # Paths from the top of the repository.
    def changed_files(kinds)
      stdout, = git("diff", "--name-only", "--no-renames", "--diff-filter=#{kinds}", "-z", base)
      stdout.force_encoding(Encoding::UTF_8).split("\0")
    end

    def directory_in_repository
      @directory_in_repository ||= git("rev-parse", "--show-prefix").first.force_encoding(Encoding::UTF_8).chomp
    end

    # Copies only the files that were changed or deleted since then.
    def with_earlier_files
      names = changed_files("DMT").grep_v(/\n/)
      stdout, = git("cat-file", "--batch", stdin_data: names.map { |name| "#{base}:#{name}\n" }.join, binmode: true)
      blobs = StringIO.new(stdout)
      Dir.mktmpdir("gemxray") do |directory|
        names.each do |name|
          # A submodule has no contents here.
          header = blobs.gets.to_s
          next if header.end_with?(" missing\n")

          path = File.join(directory, name)
          FileUtils.mkdir_p(File.dirname(path))
          File.binwrite(path, blobs.read(header.split.last.to_i))
          blobs.read(1)
        end
        root = File.join(directory, directory_in_repository).chomp("/")
        FileUtils.mkdir_p(root)
        yield config.in_directory(root)
      end
    end

    def changed_declarations
      parser = GemfileParser.new(config.gemfile_path)
      files = [config.gemfile_path, *parser.parse.filter_map(&:gemfile_path)].uniq
      now = declarations(files.map { |path| File.read(path, encoding: "utf-8") })
      earlier_files = files.to_h { |path| [path, earlier(path)] }
      before = declarations(earlier_files.values)
      differences(now, before) | differences(*[{}, earlier_files].map { |contents| evaluated(parser, contents) })
    end

    def differences(now, before)
      return [] unless now && before

      (now.keys | before.keys).reject { |name| now[name] == before[name] }
    end

    # Covers what the lines of the gems do not show, such as the blocks around them, variables, and loops.
    def evaluated(parser, contents)
      parser.dependencies(contents)&.group_by(&:name)&.transform_values do |group|
        group.map do |dependency|
          source = dependency.source
          address = source.is_a?(Bundler::Source::Rubygems) ? source.remotes.map(&:to_s) : source&.options&.transform_values(&:to_s)
          [dependency.requirement.to_s, dependency.groups, dependency.platforms, dependency.should_include?, address].inspect
        end.sort
      end
    end

    def declarations(sources)
      entries = sources.flat_map { |source| GemfileSourceParser.new(config.gemfile_path, source: source).parse }
      entries.group_by(&:name).transform_values { |group| group.map { |entry| declaration(entry) }.sort_by(&:to_s) }
    end

    # Without comments and spaces, where possible.
    def declaration(entry)
      [entry.groups, *(entry.evaluated ? [entry.version, entry.options] : entry.statement.split)]
    end

    # Also covers dependencies, and gems that a loop in the Gemfile declares.
    def changed_in_lockfile
      before = earlier(config.lockfile_path)
      return [] if before.empty? || !File.file?(config.lockfile_path)

      now = locked_names(File.read(config.lockfile_path, encoding: "utf-8"))
      before = locked_names(before)
      (now - before) | (before - now)
    end

    def changed_in_gemspecs
      Dir.glob("*.gemspec", base: config.project_root).flat_map do |name|
        path = File.join(config.project_root, name)
        now, before = [File.read(path, encoding: "utf-8"), earlier(path)].map do |content|
          content.scrub.lines.grep_v(/\A\s*#/).join.scan(CodeScanner::GEMSPEC_DEPENDENCY_PATTERN).flatten
        end
        (now - before) | (before - now)
      end
    end

    def locked_names(content)
      Bundler::LockfileParser.new(content).specs.map(&:name).uniq
    rescue StandardError => e
      raise Error, "cannot compare the lockfiles: #{e.message.lines.first.to_s.strip}"
    end

    # An empty string when the file did not exist.
    def earlier(path)
      relative = Pathname(path).relative_path_from(Pathname(config.project_root))
      stdout, _stderr, status = git("show", "#{base}:./#{relative}")
      status.success? ? stdout : ""
    end

    def git(*arguments, **options)
      Open3.capture3("git", *arguments, chdir: config.project_root, **options)
    end
  end
end
