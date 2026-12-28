# frozen_string_literal: true

require "bundler"

module GemXray
  class GemfileParser
    # The files that tell version managers which Ruby to use.
    VERSION_FILES = {
      ".ruby-version" => /^\s*(?:ruby-)?(\d+\.\d+(?:\.\d+)?)/,
      ".tool-versions" => /^ruby\s+(\d+\.\d+(?:\.\d+)?)/,
      **%w[mise.toml .mise.toml].to_h { |name| [name, /^\s*["']?ruby["']?\s*=\s*(?:\{\s*version\s*=\s*|\[\s*)?["'](\d+\.\d+(?:\.\d+)?)/] }
    }.freeze
    # Other directories may belong to other projects.
    IMAGE_FILES = "{,docker/**/,.docker/,.dockerdev/}{Dockerfile,Containerfile}*"
    IMAGE_FILE_PATTERN = %r{(?:\A|/)(?:Dockerfile|Containerfile)[^/]*\z}.freeze
    IMAGE_ARGUMENT_PATTERN = /^\s*ARG\s+(\w+)=["']?([^"'\s]+)/i.freeze
    IMAGE_PATTERN = /^\s*FROM\s+(?:--\S+\s+)*(\S+)/i.freeze
    IMAGE_VARIABLE_PATTERN = /\$(?:(\w+)|\{(\w+)(?::?-([^}]*))?\})/.freeze
    # Also the line of a variable that the Gemfile passes to "ruby", but not one that is about a gem.
    GEMFILE_RUBY_PATTERN = /^(?!\s*(?:gem\b|#)).*?(?<![\d.])(\d+\.\d+\.\d+)(?![\d.])/.freeze
    RUBY_LINE_PATTERN = /^\s*ruby[\s(]+["'](?:=\s*)?(\d+\.\d+\.\d+)["']/.freeze
    DependencyEdge = Struct.new(:name, :requirement, keyword_init: true)

    # These serve the gems of rubygems.org. Namespaces such as gem.coop/@name have gems of their own.
    PUBLIC_MIRRORS = %w[gem.coop beta.gem.coop/cooldown].freeze
    SOURCE_PATTERN = /^\uFEFF?\s*source[\s(]+["']([^"']+)/.freeze
    CUSTOM_SOURCE_OPTIONS = %i[git github gist bitbucket path source].freeze
    # Not in a line that is commented out as a whole.
    IGNORE_PATTERN = /\A\s*(?!\#(?!\s*gemxray:)).*?\#\s*gemxray:[ \t]*ignore\b[ \t]*((?:\w+(?:[ \t]*,[ \t]*\w+)*)?)/.freeze
    RUNTIME_DEPENDENCY_PATTERN = /^[^#\n]*\badd_(?:runtime_)?dependency\s*\(?\s*["']([\w.-]+)["']/.freeze
    # Unencrypted addresses of gem servers and Git repositories, in a Gemfile or a lockfile.
    INSECURE_SOURCE_PATTERN = %r{^(?!\s*\#).*?(?:\b(?:source|git)\b[\s(:=>]+|^\s+remote:\s)["']?((?:http|git)://[^"'\s]+)}.freeze

    attr_reader :gemfile_path, :lockfile_path, :warnings

    # Bundler also accepts gems.rb, whose lockfile is gems.locked.
    def self.lockfile_path_for(gemfile_path)
      File.basename(gemfile_path) == "gems.rb" ? gemfile_path.sub(/\.rb\z/, ".locked") : "#{gemfile_path}.lock"
    end

    # Appraisal and others keep more Gemfiles, such as gemfiles/rails_8.gemfile, for the code in the directory above.
    # The one above ci/gemfiles, for example, has other code, if any.
    def self.project_root_for(gemfile_path)
      directory = File.dirname(gemfile_path)
      return directory unless gemfile_path.match?(%r{/gemfiles/[^/]+\.gemfile\z})

      above = File.dirname(directory)
      Dir.glob("{Gemfile,gems.rb,Appraisals,.git,*.gemspec}", base: above).any? ? above : directory
    end

    # Bundler takes the paths in a lockfile for relative to the Gemfile of the current directory, and fails if there is none.
    def self.parse_lockfile(content, gemfile_path)
      return Bundler::LockfileParser.new(content) if ENV.key?("BUNDLE_GEMFILE")

      begin
        ENV["BUNDLE_GEMFILE"] = File.expand_path(gemfile_path)
        Bundler::LockfileParser.new(content)
      ensure
        ENV.delete("BUNDLE_GEMFILE")
      end
    end

    # An earlier lockfile can be elsewhere, together with the file that tells the version of Ruby.
    def initialize(gemfile_path, ruby_version: nil, rails_version: nil, lockfile_path: nil)
      @gemfile_path = File.expand_path(gemfile_path)
      @lockfile_path = lockfile_path || self.class.lockfile_path_for(@gemfile_path)
      @ruby_version = ruby_version
      @rails_version = rails_version
      @warnings = []
    end

    def parse
      raise Error, "Gemfile not found: #{gemfile_path}" unless File.file?(gemfile_path)

      @parse ||= begin
        dependencies = bundler_dependencies
        metadata = Hash.new { |files, path| files[path] = source_metadata(path).group_by(&:name) }

        if dependencies.empty?
          source_metadata(gemfile_path).select(&:evaluated).map { |entry| build_entry_from_metadata(entry, []) }
        else
          dependencies.group_by { |dependency| [dependency.name, declaring_file(dependency)] }.flat_map do |(name, path), group|
            declarations = File.file?(path) ? metadata[path].fetch(name, []) + calls_within_lines(group, path, metadata[path]) : []
            build_entries(group, path, declarations)
          end
        end
      end
    end

    # Files outside of the project may be shared with other projects, and a Gemfile with a lockfile of its own would no longer match that.
    def editable?(path)
      return true if path == gemfile_path

      path.start_with?("#{project_root}/") && File.file?(path) && !File.file?(self.class.lockfile_path_for(path))
    end

    # What Bundler makes of the declarations of each gem, with other contents for some paths, such as those of an earlier version.
    # Nil if that fails.
    def declarations(contents = {})
      # The scan already showed the warnings of Bundler.
      dependencies = Bundler.ui.silence { evaluate_gemfile(contents).dependencies }.reject { |dependency| only_in_gemspec?(dependency) }
      dependencies.group_by(&:name).transform_values { |group| group.map { |dependency| comparable(dependency) }.sort }
    rescue StandardError
      nil
    end

    # Analyzers named in comments such as "# gemxray:ignore unused, redundant -- systemd starts it", for each gem.
    def ignored_analyzers
      entries = parse + runtime_dependencies
      files = [gemfile_path, *entries.filter_map(&:gemfile_path)].uniq
      files.flat_map { |path| ignore_comments_in(path) }.each_with_object({}) do |(path, number, names, sets_ruby), ignored|
        gem_names = entries.select { |entry| (entry.gemfile_path || gemfile_path) == path && entry.line_range&.cover?(number) }.map(&:name).uniq
        gem_names << "ruby" if sets_ruby
        warn_about_comment(path, number) if gem_names.empty?
        gem_names.each { |gem_name| ignored[gem_name] = ignored.fetch(gem_name, []) | names }
      end
    end

    # False with a syntax error, a merge conflict, or a missing environment variable, for example.
    def evaluated?
      parse
      !@unevaluated
    end

    def insecure_sources
      files = [gemfile_path, lockfile_path].select { |path| File.file?(path) }
      addresses = files.flat_map { |path| File.read(path, encoding: "utf-8").scrub.scan(INSECURE_SOURCE_PATTERN).flatten }
      addresses.map { |address| address.sub(CREDENTIALS_PATTERN, "").chomp("/") }.uniq
    end

    # A gem can have a build for each platform, and only some of them may need another gem, such as mini_portile2 to compile nokogiri.
    def dependency_tree(all_builds: false)
      parser = lockfile_parser
      return {} unless parser

      parser.specs.each_with_object({}) do |spec, tree|
        others = all_builds ? tree.fetch(spec.name, []) : []
        tree[spec.name] = others | rewritten(spec).map do |dependency|
          DependencyEdge.new(name: dependency.name, requirement: dependency.requirement)
        end
      end
    end

    def ruby_version
      @ruby_version ||= begin
        locked = lockfile_parser&.ruby_version.to_s[/\d+\.\d+(?:\.\d+)?/]
        # Bundler makes sure that the lockfile agrees with an exact version in the Gemfile.
        exact = exact_ruby_in_gemfile
        used = version_file_rubies.dig(0, 0) unless exact
        # Otherwise, it leaves an earlier version in the lockfile as long as the Gemfile allows both. But "3.4" is less exact than "3.4.9".
        locked && (used.nil? || "#{locked}.".start_with?("#{used}.")) ? locked : used || exact || pinned_rubies.keys.first || RUBY_VERSION
      end
    end

    # The exact versions that the project runs with, and the files that name them: { "3.4.9" => [".ruby-version", "Dockerfile"] }
    # The lockfile may name an earlier one, because Bundler does not update it as long as the Gemfile allows both.
    def pinned_rubies
      named_rubies.select { |version, _names| exact_ruby?(version) }
    end

    # The same with versions such as "3.4", which leave the last part open.
    def named_rubies
      parse
      return {} if @gemfile_ruby && @gemfile_ruby.engine != "ruby"

      in_images = Dir.glob(IMAGE_FILES, base: versions_root).sort.flat_map do |name|
        image_rubies(File.join(versions_root, name)).keys.map { |version| [version, [name]] }
      end
      in_files = pinned_ruby ? [pinned_ruby] : version_file_rubies.map { |version, name| [version, [name]] }
      [*in_files, *in_images].each_with_object({}) { |(version, names), all| all[version] = all.fetch(version, []) + names }
    end

    def ruby_line(path, version)
      name = File.basename(path)
      return image_rubies(path)[version] if name.match?(IMAGE_FILE_PATTERN)

      pattern = VERSION_FILES[name] || GEMFILE_RUBY_PATTERN
      read_if_possible(path).lines.index { |line| line[pattern, 1] == version }&.succ
    end

    def rails_version(entries = parse)
      return @rails_version if @rails_version

      parser = lockfile_parser
      if parser
        rails_spec = parser.specs.find { |spec| spec.name == "rails" } || parser.specs.find { |spec| spec.name == "railties" }
        return rails_spec.version.to_s if rails_spec
      end

      dependency = entries.find { |entry| entry.name == "rails" || entry.name == "railties" }
      return nil unless dependency

      dependency.version.to_s[/\d+\.\d+(?:\.\d+)?/]
    end

    def resolved_version(gem_name)
      locked_specs[gem_name]&.version
    end

    # Since Bundler 4.1: override "rack", version: ">= 3"
    def version_override(gem_name)
      @overrides&.find { |override| override.target == gem_name && override.field == :version }
    end

    # Whether an override makes the parent need this gem instead of another one.
    def replaced?(parent, gem_name)
      @overrides.to_a.any? { |override| override.field == :with && override.from == parent && override.operation == gem_name }
    end

    # Since Bundler 4.1: override :all, required_ruby_version: :ignore_upper
    def ruby_override(gem_name)
      Bundler::Override.find_for(@overrides, gem_name, :required_ruby_version) if @overrides&.any?
    end

    # Bundler adds the platform of JRuby to the lockfile. Without a lockfile, nobody knows.
    def for_jruby?
      platforms = lockfile_parser&.platforms.to_a
      platforms.empty? || lockfile_parser.ruby_version.to_s.include?("jruby") || platforms.any? { |platform| platform.is_a?(Gem::Platform) && platform.os == "java" }
    end

    def locked_versions
      locked_specs.transform_values(&:version)
    end

    # The version below "BUNDLED WITH", and its line.
    def locked_bundler
      version = lockfile_parser&.bundler_version
      [version, Bundler.read_file(lockfile_path).lines.index { |line| line.start_with?("BUNDLED WITH") }&.+(2)] if version
    end

    # Maps the locked gems to the platforms of their builds, or "ruby" for the source.
    def locked_platforms
      (lockfile_parser&.specs || []).group_by(&:name).transform_values { |specs| specs.map { |spec| spec.platform.to_s } }
    end

    # The SHA-256 of the gems below "CHECKSUMS". Builds for single platforms have their own, so gems with such builds are left out.
    def locked_checksums
      return {} unless lockfile_parser

      sums = Bundler.read_file(lockfile_path).scan(/^  (\S+) \((\S+)\) sha256=(\h{64})\b/).to_h { |name, version, sum| [[name, version], sum] }
      locked_platforms.select { |_name, platforms| platforms == ["ruby"] }.to_h { |name, _| [name, sums[[name, locked_versions[name].to_s]]] }.compact
    end

    # Why the lockfile tells nothing about these gems, if so.
    def lockfile_problem(gems)
      return "there is no lockfile" unless File.exist?(lockfile_path)

      "the lockfile has no gems" if gems.any? && locked_versions.empty?
    end

    # The gems that someone added to the Gemfile without running Bundler. Gems for other platforms have no version in the lockfile, but are listed.
    # Conditions only count if the Gemfile could be evaluated.
    def missing_in_lockfile(gems)
      return [] if !evaluated? || lockfile_problem(gems)

      gems.reject { |gem_entry| locked_versions.key?(gem_entry.name) || lockfile_parser.dependencies.key?(gem_entry.name) }
    end

    # The locked gems that are only installed because others depend on them.
    def dependency_entries(gems)
      locked_versions.except(*gems.map(&:name)).map { |name, version| GemEntry.new(name: name, version: version.to_s) }
                     .reject { |gem_entry| local?(gem_entry) }
    end

    def from_rubygems_org?(gem_entry)
      spec = locked_specs[gem_entry.name]
      return !gem_entry.options[:unpublished] && !gem_entry.options.keys.intersect?(CUSTOM_SOURCE_OPTIONS) unless spec

      spec.source.is_a?(Bundler::Source::Rubygems) &&
        spec.source.remotes.all? { |remote| serves_rubygems_org?(remote) }
    end

    # Maps the gems that are installed from GitHub to their repository and revision.
    def github_revisions
      @github_revisions ||= locked_specs.filter_map do |name, spec|
        next unless spec.source.is_a?(Bundler::Source::Git)

        owner_repo = spec.source.uri[RepositoryFinder::GITHUB_URL_PATTERN, 1]&.delete_suffix(".git")
        [name, [owner_repo, spec.source.options["revision"]]] if owner_repo
      end.to_h
    end

    # Gems from Git, from local directories, or in a bundle path such as vendor/bundle are only visible to RubyGems under "bundle exec".
    def expose_bundle
      return if ENV.key?("BUNDLE_BIN_PATH")

      root = File.dirname(gemfile_path)
      path = Bundler::Settings.new(Pathname.new(File.expand_path(ENV.fetch("BUNDLE_APP_CONFIG", ".bundle"), root))).path
      Gem::Specification.dirs = [File.expand_path(path.path, root), *Gem.path] unless path.use_system_gems?
      expose_source_gems
    end

    # Whether the entry decides where the gem comes from, so that it matters even for a dependency of another gem.
    def sets_source?(gem_entry)
      gem_entry.options[:own_source] || gem_entry.options.keys.intersect?(CUSTOM_SOURCE_OPTIONS) || locked_specs[gem_entry.name]&.source.is_a?(Bundler::Source::Path)
    end

    # Whether the code of the gem is part of a local directory instead of a release.
    def local?(gem_entry)
      source = locked_specs[gem_entry.name]&.source
      return gem_entry.options.key?(:path) unless source

      source.is_a?(Bundler::Source::Path) && !source.is_a?(Bundler::Source::Git)
    end

    def own_gems
      own_gemspecs.keys
    end

    # What the gemspecs of the project declare. Everyone who installs its gems gets these, too.
    def runtime_dependencies
      own_gemspecs.values.uniq.flat_map do |path|
        File.readlines(path, encoding: "utf-8").each.with_index(1).filter_map do |line, number|
          name = line.scrub[RUNTIME_DEPENDENCY_PATTERN, 1]
          GemEntry.new(name: name, line_number: number, gemfile_path: path) if name
        end
      end
    end

    # Maps the gems that this project develops to the paths of their gemspecs. The Gemfile loads them with "gemspec", or they are in the
    # directory of the project. With "path '.'", Bundler also finds those in directories.
    def own_gemspecs
      parse
      root = project_root
      named = Dir.glob("#{root}/*.gemspec").flat_map do |path|
        names = [File.basename(path, ".gemspec"), *File.read(path, encoding: "utf-8").scrub.scan(/\.name\s*=\s*["']([\w.-]+)["']/).flatten]
        names.map { |name| [name, path] }
      end
      in_root = named.to_h.slice(*locked_specs.keys).select do |name, _path|
        local?(GemEntry.new(name: name)) && File.expand_path(locked_specs[name].source.path.to_s, File.dirname(gemfile_path)) == root
      end
      in_root.merge(@loaded_gemspecs.to_a.to_h { |spec| [spec.name, File.expand_path(spec.loaded_from)] }.slice(*locked_specs.keys))
    end

    # What the gemspec says to publish, relative to its directory. Empty if that is not known, for example without Git.
    # RubyGems adds the commands itself.
    def files_of(own_gem)
      (loaded_gemspec(own_gem)&.files || []) - commands_of(own_gem)
    end

    # Such as "exe/tidy".
    def commands_of(own_gem)
      spec = loaded_gemspec(own_gem)
      spec ? spec.executables.map { |name| "#{spec.bindir}/#{name}" } : []
    end

    def from_git?(gem_entry)
      source = locked_specs[gem_entry.name]&.source
      source ? source.is_a?(Bundler::Source::Git) : gem_entry.options.keys.intersect?(%i[git github gist bitbucket])
    end

    # Names of declared or locked gems that RubyGems.org does not serve.
    def unpublished_gems
      locked = (locked_specs.keys - parse.map(&:name)).map { |name| GemEntry.new(name: name) }
      (parse + locked).reject { |gem_entry| from_rubygems_org?(gem_entry) }.map(&:name)
    end

    private

    def project_root
      @project_root ||= self.class.project_root_for(gemfile_path)
    end

    # Since Bundler 4.1: override "rack", with: "other", in: "sinatra". The lockfile still lists the original dependency.
    def rewritten(spec)
      return spec.dependencies if @overrides.nil? || @overrides.none? { |override| override.field == :with }

      Bundler::Override.rewrite_dependencies(@overrides, spec.name, spec.dependencies)
    end

    def loaded_gemspec(own_gem)
      parse
      @loaded_gemspecs.to_a.find { |spec| spec.name == own_gem }
    end

    def ignore_comments_in(path)
      File.readlines(path, encoding: "utf-8").each_with_index.filter_map do |line, index|
        names = line.scrub[IGNORE_PATTERN, 1]
        next unless names
        raise Error, "#{location(path, index + 1)}: gemxray:ignore needs the names of analyzers, such as \"# gemxray:ignore unused\"" if names.empty?

        [path, index + 1, names.split(",").map { |name| name.strip.to_sym }, line.scrub.match?(/\A\uFEFF?\s*ruby[\s(]/)]
      end
    end

    def warn_about_comment(path, number)
      # Under another condition, Bundler reads this entry: if ENV["CI"] then gem "simplecov" end # gemxray:ignore unused
      return if File.readlines(path, encoding: "utf-8")[number - 1].scrub.match?(/\A[^#]*\bgem[\s(]\s*["']/)

      warnings << "#{location(path, number)}: gemxray:ignore has no effect; write it on the line of a single gem, or use overrides in .gemxray.yml"
    end

    def location(path, number)
      "#{path.delete_prefix("#{File.dirname(gemfile_path)}/")}:#{number}"
    end

    def expose_source_gems
      locked_specs.each do |name, locked|
        path = source_directories(locked.source).flat_map do |directory|
          Dir.glob("{,*/,*/*/}#{name}.gemspec", base: directory).map { |file| File.join(directory, file) }
        end.first
        spec = path && printing_to_stderr { Bundler.load_gemspec(path) }
        next unless spec

        spec.source = locked.source
        Gem::Specification.add_spec(spec)
      rescue Bundler::GemspecError
        next
      end
    end

    def source_directories(source)
      case source
      when Bundler::Source::Git
        Gem::Specification.dirs.map { |dir| File.join(File.dirname(dir), "bundler", "gems", source.extension_dir_name) }
      when Bundler::Source::Path
        [File.expand_path(source.path, File.dirname(gemfile_path))]
      else
        []
      end
    end

    def comparable(dependency)
      source = dependency.source
      address = source.is_a?(Bundler::Source::Rubygems) ? source.remotes.map(&:to_s) : source&.options&.transform_values(&:to_s)
      [dependency.requirement.to_s, dependency.groups, dependency.platforms, dependency.autorequire, dependency.should_include?, address].inspect
    end

    # An earlier lockfile is in a copy of the project, with the earlier files that name a version of Ruby.
    def versions_root
      File.expand_path(Pathname(project_root).relative_path_from(File.dirname(gemfile_path)), File.dirname(lockfile_path))
    end

    def exact_ruby_in_gemfile
      parse
      # The earlier Gemfile may not work in the copy, so only its text is read. The one that was evaluated may have read a newer .ruby-version.
      if File.dirname(lockfile_path) != File.dirname(gemfile_path)
        earlier = read_if_possible(File.join(File.dirname(lockfile_path), File.basename(gemfile_path)))[RUBY_LINE_PATTERN, 1]
        earlier ||= version_file_rubies.map(&:first).find { |version| exact_ruby?(version) }
        return earlier if earlier
      end
      @gemfile_ruby.versions.first[/\A(?:=\s*)?(\d+\.\d+\.\d+)\z/, 1] if @gemfile_ruby&.versions&.one?
    end

    def pinned_ruby
      in_gemfile = exact_ruby_in_gemfile
      exact = in_gemfile || version_file_rubies.map(&:first).find { |version| exact_ruby?(version) }
      return unless exact

      files = version_file_rubies.select { |version, _name| version == exact }.map(&:last)
      # The Gemfile may read one of the others.
      files.unshift(Pathname(gemfile_path).relative_path_from(project_root).to_s) if files.empty? || (in_gemfile && ruby_line(gemfile_path, exact))
      [exact, files]
    end

    # Maps the versions of Ruby in a Dockerfile to the lines that set them, which may be those of arguments.
    def image_rubies(path)
      arguments = {}
      lines = read_if_possible(path).lines
      lines.each.with_index(1).with_object({}) do |(line, number), found|
        name, value = line.match(IMAGE_ARGUMENT_PATTERN)&.captures
        value ||= line[IMAGE_PATTERN, 1]
        next unless value

        used = [number]
        value = value.gsub(IMAGE_VARIABLE_PATTERN) do
          argument, default = Regexp.last_match.values_at(1, 2).compact.first, Regexp.last_match(3)
          text, origins = arguments[argument]
          used = origins + used if origins
          text || default.to_s
        end
        arguments[name] = [value, used] if name
        # Rails generates "ARG RUBY_VERSION=3.4.9". Images with other names may use it, too.
        version = value[name == "RUBY_VERSION" ? /\A(\d+\.\d+(?:\.\d+)?)/ : %r{(?:\A|/)ruby:(\d+\.\d+(?:\.\d+)?)}, 1]
        found[version] ||= used.find { |origin| lines[origin - 1].include?(version) } || number if version
      end
    end

    def exact_ruby?(version)
      version.count(".") == 2
    end

    def version_file_rubies
      directories = Pathname(versions_root).ascend.to_a
      # Version managers also look above the project, where a repository with several projects may have the file.
      top = directories.index { |directory| directory.join(".git").exist? } || 0
      directories.first(top + 1).each do |directory|
        found = VERSION_FILES.filter_map do |name, pattern|
          path = directory.join(name)
          version = read_if_possible(path)[pattern, 1]
          [version, path.relative_path_from(versions_root).to_s] if version
        end
        return found if found.any?
      end
      []
    end

    # The other checks do not need these files.
    def read_if_possible(path)
      # PowerShell writes UTF-16 by default.
      File.file?(path) ? File.read(path, mode: "rb:bom|utf-8").encode("utf-8", invalid: :replace).scrub : ""
    rescue SystemCallError
      warning = "#{GemXray.display_path(path.to_s)} could not be read, so gemxray does not know the version of Ruby there"
      warnings << warning unless warnings.include?(warning)
      ""
    end

    # Without a lockfile, only the Gemfile tells that a gem comes from a private server, whose names are nobody's business.
    def unpublished?(dependency)
      source = dependency.source || @default_source
      !source.is_a?(Bundler::Source::Rubygems) || !source.remotes.all? { |remote| serves_rubygems_org?(remote) }
    end

    # Which of the gems come from there is unknown if Bundler cannot evaluate the Gemfile.
    def names_private_source?
      addresses = File.read(gemfile_path, encoding: "utf-8").scrub.scan(SOURCE_PATTERN).flatten
      !addresses.all? { |address| serves_rubygems_org?(URI(address)) }
    rescue URI::Error
      true
    end

    def serves_rubygems_org?(uri)
      uri.host.to_s.match?(/(?:\A|\.)rubygems\.org\z/) || PUBLIC_MIRRORS.include?("#{uri.host}#{uri.path}".chomp("/"))
    end

    def locked_specs
      @locked_specs ||= (lockfile_parser&.specs || []).each_with_object({}) { |spec, specs| specs[spec.name] = spec }
    end

    # Reports go to standard output, where text from the Gemfile would break JSON.
    def printing_to_stderr
      stdout = $stdout
      # Commands that the Gemfile runs write to the descriptor.
      descriptor = STDOUT.dup
      STDOUT.flush
      STDOUT.reopen(STDERR)
      $stdout = $stderr
      yield
    ensure
      $stdout = stdout
      if descriptor
        STDOUT.flush
        STDOUT.reopen(descriptor)
        descriptor.close
      end
    end

    def bundler_dependencies
      dsl = evaluate_gemfile(calls: @calls = {})
      @overrides = dsl.overrides if dsl.respond_to?(:overrides)
      @gemfile_ruby = dsl.instance_variable_get(:@ruby_version)
      @default_source = dsl.instance_variable_get(:@sources).global_rubygems_source
      @loaded_gemspecs = dsl.gemspecs
      own_names = @loaded_gemspecs.map(&:name)
      # Since Bundler 4.1, plugins are dependencies as well. Bundler itself uses them.
      dsl.dependencies.reject { |dependency| own_names.include?(dependency.name) || (dependency.respond_to?(:plugin?) && dependency.plugin?) }
    rescue StandardError => e
      @unevaluated = true
      warnings << "Gemfile could not be evaluated, so only plain gem lines were read: #{GemXray.without_passwords(evaluation_error(e.message))}"
      []
    end

    # Relative paths, as in File.read(".ruby-version"), depend on the directory. That is not always the one of the Gemfile.
    # +calls+ receives the lines that lead to each call of "gem", for the name and the file.
    def evaluate_gemfile(contents = {}, calls: {})
      evaluation = lambda do
        calls.clear
        dsl = Bundler::Dsl.new
        dsl.define_singleton_method(:gem) do |name, *arguments|
          lines = caller_locations.select { |location| location.path == @gemfile.to_s }.map(&:lineno)
          (calls[[name.to_s, File.expand_path(@gemfile.to_s)]] ||= []) << lines if lines.any?
          super(name, *arguments)
        end
        # The Gemfile calls this as well, with a path that is relative to its own. Bundler 2.4 and older would show that path in backtraces.
        dsl.define_singleton_method(:eval_gemfile) do |path, content = nil|
          path = File.expand_path(path, *@gemfile&.dirname&.to_s)
          super(path, content || contents[path])
        end
        printing_to_stderr { dsl.eval_gemfile(gemfile_path) }
        dsl
      end
      begin
        evaluation.call
      rescue StandardError
        Dir.chdir(File.dirname(gemfile_path)) { evaluation.call }
      end
    end

    # Entries that do not have lines of their own, as in: if ENV["CI"] then gem "simplecov" end
    # They have a place in the report, but GemfileEditor leaves them alone.
    def calls_within_lines(dependencies, path, metadata)
      return [] if dependencies.any? { |dependency| only_in_gemspec?(dependency) }

      name = dependencies.first.name
      known = metadata.fetch(name, []).flat_map { |declaration| (declaration.line_number..declaration.end_line).to_a }
      calls = @calls.fetch([name, path], []).reject { |lines| lines.intersect?(known) }
      return [] if calls.empty?

      source = File.readlines(path, encoding: "utf-8").map(&:scrub)
      numbers = calls.map do |lines|
        # A method or a loop in the Gemfile can make the call.
        lines.find { |number| source[number - 1].include?(name) } || lines.first
      end
      numbers.uniq.map { |number| GemfileSourceParser::Metadata.new(name: name, options: {}, line_number: number, end_line: number, evaluated: false) }
    end

    # Declarations in branches that were not taken have no dependency. They belong to the gem all the same.
    def build_entries(dependencies, path, declarations)
      remaining = declarations.dup
      matched = dependencies.map do |dependency|
        requirement = normalized_requirement(dependency.requirement)
        index = remaining.index { |declaration| declaration.evaluated && declared_requirement(declaration) == requirement } ||
                remaining.index { |declaration| !declaration.evaluated } || 0
        [dependency, remaining.delete_at(index)]
      end
      matched.each_with_index.map do |(dependency, declaration), index|
        build_entry_from_dependency(dependency, declaration, path, index.zero? ? remaining : [])
      end
    end

    def declared_requirement(declaration)
      normalized_requirement(Gem::Requirement.new(declaration.version.to_s.split(",")))
    rescue Gem::Requirement::BadRequirementError
      nil
    end

    def build_entry_from_dependency(dependency, declaration, path, untaken)
      declaration ||= GemfileSourceParser::Metadata.new(name: dependency.name, options: {})
      GemEntry.new(
        name: dependency.name,
        version: normalized_requirement(dependency.requirement),
        groups: dependency.groups.empty? ? declaration.groups : dependency.groups,
        line_number: declaration.line_number,
        end_line: declaration.end_line,
        source_line: declaration.source_line,
        autorequire: declaration.options.fetch(:require, dependency.autorequire),
        options: {
          **declaration.options, platforms: dependency.platforms,
          **(dependency.source ? { own_source: true } : {}), **(unpublished?(dependency) ? { unpublished: true } : {}),
          **(dependency.respond_to?(:force_ruby_platform) && dependency.force_ruby_platform ? { force_ruby_platform: true } : {}),
          **(left_out?(dependency) ? { left_out: true } : {}), **(only_in_gemspec?(dependency) ? { only_in_gemspec: true } : {})
        },
        gemfile_path: path,
        untaken_lines: untaken.map { |other| [other.line_number, other.end_line] },
        version_varies: declaration.computed_version? || untaken.any? { |other| other.version || other.computed_version? }
      )
    end

    # Bundler treats development dependencies like entries. Old versions only set the type.
    def only_in_gemspec?(dependency)
      dependency.type == :development || (dependency.respond_to?(:gemspec_dev_dep?) && dependency.gemspec_dev_dep?)
    end

    # By "install_if". Platforms may leave out a gem as well, but they are compared on their own.
    def left_out?(dependency)
      dependency.current_platform? && !dependency.should_include?
    end

    # Differs from the Gemfile when that calls eval_gemfile. Old versions of Bundler do not tell.
    def declaring_file(dependency)
      path = dependency.gemfile if dependency.respond_to?(:gemfile)
      path ? File.expand_path(path.to_s) : gemfile_path
    end

    def build_entry_from_metadata(metadata_entry, default_groups)
      options = metadata_entry.options
      GemEntry.new(
        name: metadata_entry.name,
        version: declared_requirement(metadata_entry),
        groups: default_groups + metadata_entry.groups.to_a + extract_inline_groups(options),
        line_number: metadata_entry.line_number,
        end_line: metadata_entry.end_line,
        source_line: metadata_entry.source_line,
        autorequire: options[:require],
        options: {
          **options, platforms: metadata_entry.platforms + Array(options[:platforms] || options[:platform]),
          **(names_private_source? ? { unpublished: true } : {}),
          **(metadata_entry.conditional || options.key?(:install_if) ? { left_out: true } : {})
        },
        gemfile_path: gemfile_path,
        version_varies: metadata_entry.computed_version?
      )
    end

    def normalized_requirement(requirement)
      return nil unless requirement

      text = Array(requirement.as_list).join(", ").strip
      text.empty? || text == ">= 0" ? nil : text
    end

    def source_metadata(path)
      GemfileSourceParser.new(path).parse
    end

    def extract_inline_groups(options)
      values = []
      values.concat(Array(options[:group]))
      values.concat(Array(options[:groups]))
      values.map { |value| value.to_s.delete_prefix(":").to_sym }
    end

    def lockfile_parser
      return nil unless File.exist?(lockfile_path)

      @lockfile_parser ||= self.class.parse_lockfile(Bundler.read_file(lockfile_path), gemfile_path)
    rescue StandardError => e
      # Going on without the lockfile would report no vulnerabilities, although nothing was checked.
      raise Error, "#{File.basename(lockfile_path)} could not be read: #{first_line(e.message)}"
    end

    # Bundler explains the error in several lines: a description, for syntax errors the marked code, and the place.
    def evaluation_error(message)
      # Errors in a file that the Gemfile evaluates have the introduction twice.
      message = message.scrub.gsub(/^\[!\] There was an error parsing `.*?`: /, "")
      path, line = message.match(/^ #  from (.+):(\d+)$/)&.captures
      text = first_line(message).delete_suffix(". Bundler cannot continue.")
      if text.match?(/\Asyntax errors? found/)
        line = message[/^> *(\d+) \|/, 1] || line
        reason = message[/^ +\| +\^~* (.+)/, 1]
        text = "syntax error, #{reason.delete_suffix(', ignoring it')}" if reason
      end
      path ? "#{GemXray.display_path(path)}:#{line}: #{text}" : text
    end

    def first_line(message)
      message.scrub.lines.map(&:strip).find { |line| !line.empty? }
    end
  end
end
