# frozen_string_literal: true

require "bundler"
require "fileutils"
require "open3"
require "pathname"
require "stringio"
require "tmpdir"

module GemXray
  # The gems that were added, removed, or declared differently since a Git revision, including uncommitted changes.
  # Updates to other versions count only for what they bring in, such as a vulnerability that the earlier version did not have.
  class ChangedGems
    # The analyzers behind the reasons that other changes can cause.
    COMPARED_REASONS = {
      unused: :unused, version_redundant: :version, missing: :missing, security_vulnerability: :security, end_of_life: :security,
      deprecated_yanked: :deprecated, license_unknown: :license, license_violation: :license
    }.freeze

    attr_reader :names

    def initialize(config, since)
      @config = config
      @base = common_ancestor(since)
      @names = changed_declarations | changed_in_lockfile | changed_in_gemspecs
    end

    def select(results)
      return results if new_project?

      others = results.reject { |result| changed?(result) }
      results - (others - caused_by_other_changes(others))
    end

    # What the lockfile had before. The code may still need it.
    def removed_gems
      return [] if @removed_names.to_a.empty?

      with_earlier_files do |earlier_config|
        before = GemfileParser.new(config.gemfile_path, lockfile_path: earlier_config.lockfile_path)
        unpublished = before.unpublished_gems
        # Those that brought in the others come first.
        dependencies = before.dependency_tree.values.flatten.map(&:name)
        brought_in, others = before.locked_versions.slice(*@removed_names).partition { |name, _version| dependencies.include?(name) }
        (others + brought_in).map do |name, version|
          GemEntry.new(name: name, version: version.to_s, options: unpublished.include?(name) ? { unpublished: true } : {})
        end
      end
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

    # The last use of a gem is gone, a new one needs a gem that is not there, or a new version of Ruby or Rails replaces a gem.
    # Another version of a gem may be vulnerable, yanked, or under another license.
    def caused_by_other_changes(results)
      return [] if results.none? { |result| result.reasons.any? { |reason| COMPARED_REASONS.include?(reason.type) } }

      with_earlier_files do |earlier_config|
        now, before = [config, earlier_config].map do |item|
          GemfileParser.new(config.gemfile_path, ruby_version: config.ruby_version, rails_version: config.rails_version,
                                                 lockfile_path: item.lockfile_path)
        end
        found_before = Hash.new do |found, analyzer|
          # What is unused now, but not with the earlier version of the changed files, has just lost its last use.
          code, parser = analyzer == :unused ? [earlier_config, now] : [config, before]
          found[analyzer] = Scanner.new(code).found_by(analyzer, parser, now.parse).flat_map { |result| result.reasons.map { |reason| identity(result, reason) } }
        end
        needed = missing_because_of_changes(results, before)
        results.select { |result| needed.include?(result) || result.reasons.any? { |reason| new?(result, reason, found_before) } }
      end
    end

    def new?(result, reason, found_before)
      # Whether production lacks a gem of the Gemfile depends on more than the versions.
      return false if reason.type == :missing && result.locations.any?

      analyzer = COMPARED_REASONS[reason.type]
      !analyzer.nil? && !found_before[analyzer].include?(identity(result, reason))
    end

    # The rest of the text can differ, such as the version. A gem that was vulnerable before can have more vulnerabilities now.
    def identity(result, reason)
      [result.gem_name, reason.type, reason.advisories]
    end

    def missing_because_of_changes(results, before)
      code = changed_code
      # Changed gems may have brought others into production.
      installed_before = DependencyResolver.new(before.dependency_tree).installed_by(names)
      results.select do |result|
        reason = result.reasons.find { |item| item.type == :missing }
        reason && (code.include?(reason.place&.path) || installed_before.include?(result.gem_name))
      end
    end

    def new_project?
      (changed_files("A") + untracked_files).include?("#{directory_in_repository}#{config.gemfile_path.delete_prefix("#{config.project_root}/")}")
    end

    def changed_code
      root = Pathname(config.project_root)
      top = Pathname(directory_in_repository)
      (changed_files("AM") + untracked_files).map do |name|
        File.expand_path(Pathname(name).relative_path_from(top), root)
      end
    end

    # Paths from the top of the repository.
    def changed_files(kinds)
      names_in(git("-c", "diff.relative=false", "diff", "--name-only", "--no-renames", "--diff-filter=#{kinds}", "-z", base))
    end

    def untracked_files
      names_in(git("ls-files", "--others", "--exclude-standard", "--full-name", "-z", ":/"))
    end

    def names_in(output)
      output.first.b.split("\0").map { |name| name.force_encoding(Encoding::UTF_8) }.select(&:valid_encoding?)
    end

    def directory_in_repository
      @directory_in_repository ||= git("rev-parse", "--show-prefix").first.force_encoding(Encoding::UTF_8).chomp
    end

    # Copies only the files that were changed or deleted since then, and those that tell the versions of Ruby and Rails.
    def with_earlier_files
      Dir.mktmpdir("gemxray") do |directory|
        root = File.join(directory, directory_in_repository).chomp("/")
        # The parser looks for the files with the version of Ruby up to the top of the repository.
        FileUtils.mkdir_p([root, File.join(directory, ".git")])
        parents = Pathname("/#{directory_in_repository}").ascend.map { |path| path.to_s.delete_prefix("/") }
        own_files = [config.lockfile_path, config.gemfile_path, *Dir.glob("#{config.project_root}/#{GemfileParser::IMAGE_FILES}")]
        version_files = own_files.map { |path| "#{directory_in_repository}#{path.delete_prefix("#{config.project_root}/")}" } +
                        parents.product(GemfileParser::VERSION_FILES.keys).map { |parent, name| File.join(parent, name).delete_prefix("/") }
        copy_earlier(changed_files("DMT") | version_files, directory)
        top = File.expand_path("../" * directory_in_repository.count("/"), config.project_root)
        # Without an earlier version, for example because Git ignores the file, nothing tells that it changed.
        # But a new file with the version of Ruby, such as a Dockerfile, brings that in.
        added = (changed_files("A") + untracked_files).select { |name| name.match?(GemfileParser::IMAGE_FILE_PATTERN) || GemfileParser::VERSION_FILES.key?(File.basename(name)) }
        (version_files - added).each do |name|
          current = File.join(top, name)
          copy = File.join(directory, name)
          next if !File.file?(current) || !File.readable?(current) || File.exist?(copy)

          FileUtils.mkdir_p(File.dirname(copy))
          FileUtils.cp(current, copy)
        end
        yield config.in_directory(root)
      end
    end

    def copy_earlier(names, directory)
      names = names.grep_v(/\n/)
      stdout, = git("cat-file", "--batch", "--follow-symlinks", stdin_data: names.map { |name| "#{base}:#{name}\n" }.join, binmode: true)
      blobs = StringIO.new(stdout)
      names.each do |name|
        header = blobs.gets.to_s
        next if header.end_with?(" missing\n")

        # Submodules, directories, and links to other places have contents that are of no use here.
        content = blobs.read(header.split.last.to_i)
        blobs.read(1)
        next unless header.split[-2] == "blob"

        path = File.join(directory, name)
        FileUtils.mkdir_p(File.dirname(path))
        File.binwrite(path, content)
      end
    end

    def parser
      @parser ||= GemfileParser.new(config.gemfile_path)
    end

    def changed_declarations
      files = [config.gemfile_path, *parser.parse.filter_map(&:gemfile_path)].uniq
      now = declarations(files.map { |path| File.read(path, encoding: "utf-8") })
      earlier_files = files.to_h { |path| [path, earlier(path)] }
      before = declarations(earlier_files.values)
      # Bundler also sees what the lines of the gems do not show, such as the blocks around them, variables, and loops.
      differences(now, before) | differences(parser.declarations, parser.declarations(earlier_files))
    end

    def differences(now, before)
      return [] unless now && before

      (now.keys | before.keys).reject { |name| now[name] == before[name] }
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
      before = locked_names(before, " of commit #{base[0, 7]}")
      @removed_names = now.empty? ? [] : before - now
      (now - before) | (before - now)
    end

    def changed_in_gemspecs
      (Dir.glob("#{config.project_root}/*.gemspec") | parser.own_gemspecs.values).flat_map do |path|
        now, before = [File.read(path, encoding: "utf-8"), earlier(path)].map do |content|
          content.scrub.lines.grep_v(/\A\s*#/).join.scan(CodeScanner::GEMSPEC_DEPENDENCY_PATTERN).flatten
        end
        (now - before) | (before - now)
      end
    end

    def locked_names(content, revision = "")
      GemfileParser.parse_lockfile(content, config.gemfile_path).specs.map(&:name).uniq
    rescue StandardError => e
      raise Error, "cannot compare the lockfiles: #{e.message.lines.first.to_s.strip.sub(/\AYour \S+/) { "#{File.basename(config.lockfile_path)}#{revision}" }}"
    end

    # An empty string when the file did not exist.
    def earlier(path)
      relative = Pathname(path).relative_path_from(Pathname(config.project_root))
      # Nothing tells whether a file outside of the repository changed.
      return File.read(path, encoding: "utf-8") if relative.each_filename.count("..") > directory_in_repository.count("/")

      stdout, _stderr, status = git("show", "#{base}:./#{relative}")
      status.success? ? stdout : ""
    end

    def git(*arguments, **options)
      Open3.capture3("git", *arguments, chdir: config.project_root, **options)
    rescue Errno::ENOENT
      raise Error, "--since needs Git, which is not installed"
    end
  end
end
