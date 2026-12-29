# frozen_string_literal: true

module GemXray
  # Finds where the code uses a gem. The analyzer for unused gems decides, looking at fewer and fewer files and then lines,
  # so that both always agree.
  class UsageFinder < Analyzers::UnusedAnalyzer
    MAX_USAGES = 10

    # +reason+ tells why the gem counts as used without a place in the code, and +finding+ is what the scan reports.
    Explanation = Struct.new(:gem_name, :locations, :usages, :reason, :finding, :installed_through, :needed_by, :ignored, :in_bundle, :warnings, keyword_init: true)
    # +line+ is nil if the file itself is the sign, such as a Rakefile for rake.
    Usage = Struct.new(:path, :line, :text)

    # Reads each file once, and then answers for any part of the project.
    class PartialScanner < CodeScanner
      # The project does not have the +missing_gem+, so even "devise :recoverable" is worth a look.
      def initialize(config, gem_names:, missing_gem: nil)
        super(config, gem_names: [*gem_names, *missing_gem])
        @missing_gem = missing_gem
        @call_pattern = /^[ \t]+#{Regexp.escape(missing_gem)}(?:[ \t]+(?::\w|\w+:|do\b)|[ \t]*$)/ if missing_gem
        @globs = {}
      end

      def scan(only: nil, lines: nil)
        @only = only&.to_set
        @lines = lines
        super()
      end

      def files
        [*@all_files, *@asset_files.values, *@globs.values.flatten].uniq
      end

      private

      def scan_files
        among_selected(@all_files ||= super)
      end

      def scan_in_processes(files)
        return scan_all(files) if @lines

        @payloads ||= super(@all_files).to_h { |payload| [payload.fetch(:path), payload] }
        @payloads.values_at(*files).compact
      end

      def mentions_in(content, path)
        @call_pattern && content.match?(@call_pattern) ? super + [@missing_gem] : super
      end

      def asset_gems
        ASSET_GEMS.values_at(*@asset_files.select { |_extension, path| among_selected([path]).any? }.keys).flatten
      end

      def root_glob(patterns)
        among_selected(@globs[patterns] ||= super)
      end

      def among_selected(paths)
        @only ? paths.select { |path| @only.include?(path) } : paths
      end

      def read_source(path)
        @lines ? super&.lines&.slice(@lines)&.join : super
      end
    end

    class PartialAssetReferences < AssetReferences
      def select(only, lines)
        @only = only
        @lines = lines
      end

      public :files

      private

      def references
        @names ||= Hash.new { |names, path| names[path] = names_in(path) }
        (@only ? @only & files : files).flat_map { |path| @lines ? names_in(path) : @names[path] }.to_set.then { |names| [names] }
      end

      def read(path)
        @lines ? super.lines[@lines].to_a.join : super
      end
    end

    def initialize(config:, gemfile_parser:, missing_gem: nil, **others)
      @scanner = PartialScanner.new(config, gem_names: gemfile_parser.parse.map(&:name), missing_gem: missing_gem)
      super(config: config, gemfile_parser: gemfile_parser, **others)
      @asset_references = PartialAssetReferences.new(config)
    end

    def explain(gem_entry, gems)
      direct = gems.include?(gem_entry)
      declared = direct ? [] : declared_in_gemspecs(gem_entry.name)
      reason = reason_without_code(gem_entry, gems) if direct
      # What counts without any code has no place there, but the code may use the gem as well.
      @usage = lambda do
        next gem_used?(gem_entry, gems) if direct && reason.nil?

        used_directly?(gem_entry) || (declared.empty? && code_snapshot.dependency_used?(gem_entry.name))
      end
      look_at(nil)
      usages = @usage.call ? find_usages(gem_entry) : []
      look_at(nil)
      finding = finding_for(gem_entry, gems) if (direct || declared.any?) && (reason.nil? || known_dev_tool?(gem_entry.name)) && usages.all? { |usage| test?(usage.path) }

      Explanation.new(
        gem_name: gem_entry.name, locations: (declared + gems.select { |entry| entry.name == gem_entry.name }).flat_map { |entry| locations_of(entry) },
        usages: usages, reason: reason, finding: finding, installed_through: path_to(gem_entry, gems),
        needed_by: dependency_resolver.requirements_on(gem_entry.name),
        ignored: (direct || declared.any?) && (skipped?(gem_entry) || config.ignored_analyzers(gem_entry.name).include?(:unused))
      )
    end

    private

    # This looks at all gems, so it is left out if the code of the application uses the gem.
    def finding_for(gem_entry, gems)
      analyze(gems).find { |result| result.gem_name == gem_entry.name }
    end

    def declared_in_gemspecs(gem_name)
      gemfile_parser.runtime_dependencies.select { |entry| entry.name == gem_name }
    end

    def locations_of(gem_entry)
      build_result(gem_entry: gem_entry, type: :unused, severity: :info, detail: "").locations
    end

    def look_at(files, lines: nil)
      @asset_references.select(files, lines)
      @code_snapshot = @scanner.scan(only: files, lines: lines)
    end

    def reason_without_code(gem_entry, gems)
      return "gemxray knows it as a tool for development, which the code does not have to mention" if known_dev_tool?(gem_entry.name)
      return "Jekyll and Nanoc load all gems of its group" if gem_entry.groups.intersect?(PLUGIN_GROUPS)

      look_at([])
      return "it does its work as soon as Bundler or Rails loads it, so the code does not have to mention it" if gem_used?(gem_entry, gems)

      loader = undeclared_loader(gem_entry, gems)
      "#{loader} does not load without it, but does not declare the dependency" if loader
    end

    def find_usages(gem_entry)
      files = @scanner.files
      files |= @asset_references.files if assets_of(gem_entry).any?
      tests, others = files.partition { |path| test?(path) }
      [others, tests].reduce([]) { |found, paths| found + files_with_usage(paths, MAX_USAGES + 1 - found.length) }.map { |path| usage_in(path, gem_entry.name) }
    end

    def test?(path)
      path.delete_prefix("#{config.project_root}/").match?(CodeScanner::TEST_PATTERN)
    end

    def files_with_usage(files, limit)
      return [] if files.empty? || limit < 1

      look_at(files)
      return [] unless @usage.call
      return files if files.one?

      files.each_slice((files.length / 2.0).ceil).reduce([]) { |found, half| found + files_with_usage(half, limit - found.length) }
    end

    # The first line that makes the file a sign of usage together with those above.
    # It can take two: "%w[jwt json].each do |name|" and "require name" below. Then the one with the name tells more.
    def usage_in(path, gem_name)
      lines = File.read(path, encoding: "utf-8").scrub.lines
      last = (0..lines.length).bsearch { |count| used_in_lines?(path, 0...count) }.to_i
      return Usage.new(path) if last.zero?

      unless lines[last - 1].include?(gem_name)
        first = (1...last).bsearch { |start| !used_in_lines?(path, start...last) } || last
        last = first if lines[first - 1].include?(gem_name)
      end
      Usage.new(path, last, without_secrets(lines[last - 1].strip, path))
    end

    def without_secrets(text, path)
      File.basename(path).start_with?(".env") ? text.sub(/=.*/, "=...") : GemXray.without_passwords(text)
    end

    def used_in_lines?(path, range)
      look_at([path], lines: range)
      @usage.call
    end
  end
end
