# frozen_string_literal: true

require "optparse"

module GemXray
  class CLI
    include Concurrent

    HelpRequested = Class.new(StandardError)
    COMMANDS = %w[scan clean pr why licenses init version help].freeze

    def self.start(argv = ARGV, out: $stdout, err: $stderr, stdin: $stdin)
      new(argv, out: out, err: err, stdin: stdin).run
    end

    def initialize(argv, out:, err:, stdin:)
      @argv = argv.dup
      @out = out
      @err = err
      @stdin = stdin
    end

    def run
      command = extract_command

      case command
      when "scan" then run_scan(@argv)
      when "clean" then run_clean(@argv)
      when "pr" then run_pr(@argv)
      when "why" then run_why(@argv)
      when "licenses" then run_list_licenses(@argv)
      when "init" then run_init(@argv)
      when "version"
        out.puts(GemXray::VERSION)
        0
      else
        out.puts(help_text)
        0
      end
    rescue HelpRequested
      0
    rescue OptionParser::ParseError => e
      err.puts("Error: #{e.message}", %(Run "gemxray help #{command}" to list the options.))
      1
    rescue Error => e
      err.puts("Error: #{GemXray.without_passwords(e.message)}")
      1
    rescue SystemCallError => e
      # "Permission denied @ rb_sysopen - Gemfile" also names a function of Ruby.
      err.puts("Error: #{e.message.sub(/ @ \w+/, '')}")
      1
    rescue Interrupt
      err.puts
      130
    ensure
      Cache.clean
    end

    private

    attr_reader :out, :err, :stdin

    def extract_command
      return "scan" if @argv.empty?
      return "help" if %w[-h --help].include?(@argv.first)
      return "scan" if @argv.first.start_with?("-")

      command = @argv.shift
      # "help scan" is the same as "scan --help".
      command, @argv = @argv.first, ["--help"] if command == "help" && @argv.first&.match?(/\A(?!version\z|help\z|-)/)
      return command if COMMANDS.include?(command)

      raise Error, "unknown command: #{command}#{GemXray.suggestion(command, COMMANDS)}"
    end

    def run_scan(argv)
      options = parse_scan_options(argv)
      since = options.delete(:since)
      config = Config.load(options)
      changed = ChangedGems.new(config, since) if since
      config.removed_gems = changed.removed_gems if changed
      report = scan(config)
      report = only_changed(report, changed, since) if changed
      formatter = formatter_for(config)
      out.puts(formatter.render(report))
      # Otherwise, a warning can end up in the last line of the report where a log has both.
      out.flush
      print_warnings(report)
      write_job_summary(report) if config.format == "github"
      config.ci_failure?(report.results, warnings: report.warnings) ? 1 : 0
    end

    def only_changed(report, changed, since)
      results = changed.select(report.results)
      first, more = changed.names.sort.partition.with_index { |_name, index| index < 10 }
      names = first.empty? ? "no gems" : first.join(", ")
      names += ", and #{more.length} more" if more.any?
      caused = results.reject { |result| changed.changed?(result) }.map(&:gem_name)
      names += ". Also affected: #{caused.join(', ')}" if caused.any?
      err.puts("Changed since #{since}: #{names}. Findings for other gems, not shown: #{report.results.length - results.length}")
      report.with_results(results)
    end

    # GitHub shows only ten annotations of each level per step.
    def write_job_summary(report)
      path = ENV["GITHUB_STEP_SUMMARY"].to_s
      File.write(path, Formatters::Markdown.new.render(report), mode: "a") unless path.empty?
    end

    # The first scan waits for many lookups, so a terminal shows that something is going on.
    def scan(config, **options)
      err.print("Scanning...") if styled?(err)
      Scanner.new(config, **options).run
    ensure
      err.print("\r\e[K") if styled?(err)
    end

    def styled?(stream)
      stream.tty? && ENV["TERM"] != "dumb" && ENV["NO_COLOR"].to_s.empty?
    end

    # Kept off standard output so that JSON and YAML stay parseable.
    def print_warnings(report)
      report.warnings.each { |warning| err.puts("Warning: #{GemXray.plain(warning)}") }
    end

    def run_clean(argv)
      options = parse_clean_options(argv)
      config = Config.load(options)
      report = scan(config, cleanup_only: true)
      print_warnings(report)
      editor = Editors::GemfileEditor.new(config.gemfile_path)
      candidates = without_orphans(select_for_cleanup(report.results.select(&:cleanup_candidate?), config, editor))

      if candidates.empty?
        out.puts("No removable gems were selected.")
        return 0
      end

      outcome = editor.apply(candidates, dry_run: config.dry_run?, comment: config.comment?, backup: true)
      print_outcome(candidates, outcome, config)
      finish_clean(editor, outcome, config) if outcome.removed.any? && !config.dry_run?
      0
    end

    # The backup comes first, because "bundle install" can fail.
    def finish_clean(editor, outcome, config)
      out.puts("Backup: #{outcome.edited_paths.map { |path| "#{GemXray.display_path(path)}.bak" }.join(', ')}")
      if config.bundle_install?
        out.puts(editor.bundle_install!)
      elsif File.exist?(config.lockfile_path)
        out.puts("Next: run `bundle install#{GemXray.gemfile_option(config.gemfile_path)}` to update #{File.basename(config.lockfile_path)}")
      end
    end

    def select_for_cleanup(results, config, editor)
      return results.select(&:auto_removable?) if config.auto_fix?

      removable, others = results.partition { |result| editor.removable?(result) }
      print_skipped(others.map(&:gem_name))
      interactive_selection(removable)
    end

    def print_skipped(names)
      out.puts("Skipped: #{names.join(', ')} (could not be removed safely; remove by hand)") if names.any?
    end

    def print_outcome(candidates, outcome, config)
      out.puts("Candidates: #{candidates.map(&:gem_name).join(', ')}")
      out.puts(outcome.preview) if config.dry_run? && !outcome.preview.to_s.empty?
      out.puts("#{config.dry_run? ? 'Would remove' : 'Removed'}: #{outcome.removed.join(', ')}") unless outcome.removed.empty?
      print_skipped(outcome.skipped)
    end

    def run_pr(argv)
      options = parse_pr_options(argv)
      config = Config.load(options)
      report = scan(config, cleanup_only: true)
      print_warnings(report)
      # Nobody is asked, and these entries are probably there on purpose.
      intended, candidates = report.results.select(&:cleanup_candidate?).partition(&:info?)
      out.puts("Left out: #{intended.map(&:gem_name).join(', ')} (severity info; run gemxray clean to decide about them)") if intended.any?
      cleanup_results = without_orphans(candidates)
      raise Error, "no PR candidates were found" if cleanup_results.empty?

      github_pr = Editors::GithubPr.new(config)
      result = github_pr.create(
        cleanup_results,
        per_gem: options.fetch(:per_gem, config.github_per_gem?),
        bundle_install: options.fetch(:bundle_install, config.github_bundle_install?),
        comment: config.comment?
      )

      print_warnings(github_pr)
      pull_requests = Array(result[:pull_requests])
      if pull_requests.length <= 1
        out.puts("Branch: #{result[:branch]}")
        out.puts("PR: #{result[:pr_url]}")
      else
        out.puts("Created #{pull_requests.length} PRs:")
        pull_requests.each do |pull_request|
          label = pull_request[:gem_name] || Array(pull_request[:gem_names]).join(", ")
          out.puts("#{label}: #{pull_request[:pr_url]} (#{pull_request[:branch]})")
        end
      end
      0
    end

    def run_why(argv)
      options = {}
      names = parse(argv, arguments: 1) do |parser|
        parser.banner = "Usage: gemxray why GEM [options]"
        data_format_option(parser, options)
        project_options(parser, options)
      end
      raise Error, "name a gem, such as: gemxray why rack" if names.first.to_s.empty?

      config = Config.load(options)
      scanner = Scanner.new(config)
      explanation = scanner.explain(names.first)
      unless explanation
        hint = names.first == "bundler" ? ", because it installs the others. The lockfile names its version below BUNDLED WITH" : GemXray.suggestion(names.first, scanner.installed_gems)
        raise Error, "#{names.first} is not in the bundle#{hint}"
      end

      formatter = Formatters::Why.new(explanation)
      print_data(config.format, formatter.to_h) { out.puts(formatter.lines) }
      out.flush
      print_warnings(explanation)
      0
    end

    def run_list_licenses(argv)
      options = parse_list_licenses_options(argv)
      with_dependencies = options.delete(:all)
      config = Config.load(options)
      complete = config.format == "cyclonedx"
      gemfile_parser = GemfileParser.new(config.gemfile_path)
      http = HttpClient.new(cache_ttl: config.cache_ttl)
      fetcher = LicenseFetcher.new(http: http)
      gemfile_parser.expose_bundle
      gems = gemfile_parser.parse
      if with_dependencies || complete
        raise Error, "#{complete ? "--format cyclonedx" : "--all"} needs a lockfile, run bundle lock first" if gemfile_parser.locked_versions.empty?

        gems += gemfile_parser.dependency_entries(gems)
      end

      entries = concurrent_filter_map(gems) do |gem_entry|
        fetcher.fetch(
          gem_entry.name,
          version: gemfile_parser.resolved_version(gem_entry.name) || gem_entry.version,
          published: gemfile_parser.from_rubygems_org?(gem_entry),
          github: gemfile_parser.github_revisions[gem_entry.name]
        )
      end.sort_by(&:name)
      [*gemfile_parser.warnings, *http.failure_messages].each { |warning| err.puts("Warning: #{GemXray.plain(warning)}") }

      if complete
        out.puts(Formatters::Cyclonedx.new(gemfile_parser).render(entries, project_name: File.basename(config.project_root)))
        return 0
      end

      print_data(config.format, entries.map { |e| license_entry_to_h(e) }) { render_license_table(entries) }
      0
    ensure
      http&.close
    end

    def run_init(argv)
      options = { force: false }
      parse(argv) do |parser|
        parser.banner = "Usage: gemxray init [--force]"
        parser.on("--force", "overwrite an existing config file") { options[:force] = true }
        parser.on("-h", "--help", "show help") do
          out.puts(parser)
          raise HelpRequested
        end
      end

      path = File.expand_path(Config::DEFAULT_CONFIG_PATH)
      existing = Config::CONFIG_PATHS.find { |name| File.exist?(name) }
      raise Error, "#{existing} already exists" if existing && !options[:force]

      File.write(path, Config::TEMPLATE)
      out.puts("created #{Config::DEFAULT_CONFIG_PATH}")
      0
    end

    def parse_scan_options(argv)
      options = {}

      parse(argv) do |parser|
        parser.banner = "Usage: gemxray scan [options]"
        common_options(parser, options)
        parser.on("--since REF", "report only findings about gems or code that changed since this Git revision") do |value|
          options[:since] = value
        end
      end

      options
    end

    def parse_clean_options(argv)
      options = {}

      parse(argv) do |parser|
        parser.banner = "Usage: gemxray clean [options]"
        common_options(parser, options)
        parser.on("--auto-fix", "remove only danger level gems without prompting") { options[:auto_fix] = true }
        parser.on("--dry-run", "show targets without writing Gemfile") { options[:dry_run] = true }
        parser.on("--comment", "leave a comment in place of the removed gem line") { options[:comment] = true }
        parser.on("--[no-]bundle", "run bundle install after editing") { |value| options[:bundle_install] = value }
      end

      options
    end

    def parse_pr_options(argv)
      options = {}

      parse(argv) do |parser|
        parser.banner = "Usage: gemxray pr [options]"
        common_options(parser, options)
        parser.on("--[no-]bundle", "run bundle install before committing (default: yes)") do |value|
          options[:bundle_install] = value
        end
        parser.on("--comment", "leave comments in Gemfile instead of deleting lines") { options[:comment] = true }
        parser.on("--per-gem", "create one PR per gem") { options[:per_gem] = true }
      end

      options
    end

    def parse_list_licenses_options(argv)
      options = {}

      parse(argv) do |parser|
        parser.banner = "Usage: gemxray licenses [options]"
        parser.on("-a", "--all", "include the gems that others depend on") { options[:all] = true }
        data_format_option(parser, options, %w[terminal json yaml csv cyclonedx])
        project_options(parser, options)
      end

      options
    end

    def data_format_option(parser, options, formats = %w[terminal json yaml])
      parser.on("-f", "--format FORMAT", formats, "output format (#{formats.join(', ')})") { |value| options[:format] = value }
    end

    def print_data(format, data)
      case format
      when "json" then out.puts(JSON.pretty_generate(data))
      when "yaml" then out.puts(Formatters::Yaml.dump(data))
      when "csv" then out.puts(csv_lines(data))
      else yield
      end
    end

    def csv_lines(rows)
      [%w[name version licenses source homepage], *rows.map(&:values)].map do |row|
        row.map { |value| csv_field([*value].join(" | ")) }.join(",")
      end
    end

    # The library csv is not part of Ruby 3.4. Spreadsheets run a text such as "=1+1" from a gemspec unless a quote precedes it.
    def csv_field(text)
      text = text.gsub(/\s+/, " ").strip.sub(/\A(?=[=+\-@])/, "'")
      text.match?(/[",]/) ? %("#{text.gsub('"', '""')}") : text
    end

    def project_options(parser, options)
      parser.on("-g", "--gemfile PATH", "path to Gemfile") { |value| options[:gemfile_path] = value }
      parser.on("--config PATH", "path to .gemxray.yml") { |value| options[:config_path] = value }
      parser.on("--no-cache", "ignore cached responses") { options[:cache_ttl] = 0 }
      parser.on("-h", "--help", "show help") do
        out.puts(parser)
        raise HelpRequested
      end
    end

    def parse(argv, arguments: 0, &)
      parser = OptionParser.new(&)
      parser.parse!(argv)
      return argv if argv.length <= arguments

      extra = argv[arguments]
      raise Error, "unexpected argument: #{extra}#{' (use --gemfile to name another Gemfile)' if File.file?(extra)}"
    rescue OptionParser::InvalidArgument => e
      # The help line of the option lists the values.
      raise Error, [e.message, *parser.to_a.grep(/#{e.args.first[/\A(--[\w-]+|-\w)/]}\b/)].join("\n")
    end

    def common_options(parser, options)
      parser.on("-f", "--format FORMAT", %w[terminal json yaml markdown github sarif gitlab junit overrides],
                "output format (terminal, json, yaml, markdown, github, sarif, gitlab, junit, overrides)") { |value| options[:format] = value }
      parser.on("-g", "--gemfile PATH", "path to Gemfile") { |value| options[:gemfile_path] = value }
      parser.on("--only LIST", "comma separated analyzers (unused,redundant,version,missing,license,archive,security,deprecated,unmaintained)") do |value|
        options[:only] = value.split(",")
      end
      parser.on("--except LIST", "comma separated analyzers to leave out") { |value| options[:except] = value.split(",") }
      parser.on("--ruby VERSION", "check against this Ruby version, for example before an upgrade") do |value|
        options[:ruby_version] = value
      end
      parser.on("--rails VERSION", "check against this Rails version, for example before an upgrade") do |value|
        options[:rails_version] = value
      end
      parser.on("--severity LEVEL", %w[info warning danger], "minimum severity to report (info, warning, danger)") do |value|
        options[:severity] = value
      end
      parser.on("--fail-on LEVEL", %w[info warning danger], "minimum reported severity that makes --ci exit 1 (info, warning, danger)") do |value|
        options[:ci_fail_on] = value
      end
      parser.on("--ci", "exit with status 1 when findings at or above fail-on level are found") { options[:ci] = true }
      parser.on("--strict", "make --ci exit 1 as well when a warning says that the scan is incomplete") { options[:strict] = true }
      parser.on("--config PATH", "path to .gemxray.yml") { |value| options[:config_path] = value }
      parser.on("--no-cache", "ignore cached responses and advisories") { options[:cache_ttl] = 0 }
      parser.on("-h", "--help", "show help") do
        out.puts(parser)
        raise HelpRequested
      end
    end

    def formatter_for(config)
      case config.format
      when "terminal" then Formatters::Terminal.new(color: styled?(out))
      when "json" then Formatters::Json.new
      when "yaml" then Formatters::Yaml.new
      when "markdown" then Formatters::Markdown.new
      when "github" then Formatters::Github.new(gemfile_path: config.gemfile_path)
      when "sarif" then Formatters::Sarif.new(gemfile_path: config.gemfile_path)
      when "gitlab" then Formatters::Gitlab.new(gemfile_path: config.gemfile_path)
      when "junit" then Formatters::Junit.new(gemfile_path: config.gemfile_path, fails: config.method(:fails_ci?))
      when "overrides" then Formatters::Overrides.new(existing: config.overrides)
      else
        raise Error, "unknown format: #{config.format}"
      end
    end

    def without_orphans(results)
      removable = Result.removable_together(results)
      (results - removable).each do |result|
        out.puts("Kept: #{result.gem_name} (#{result.provided_by}, which brings it in, is being removed)")
      end
      removable
    end

    def interactive_selection(results)
      out.puts("y: remove, a: remove this gem and all that follow, q: keep this gem and all that follow, anything else: keep") if results.length > 1
      results.each_with_index.with_object([]) do |(result, index), selected|
        heading = "[#{index + 1}/#{results.length}] #{result.gem_name} (#{result.type_label})"
        out.puts([heading, *result.locations].join(" "), result.details.map { |detail| "  - #{detail}" })
        out.print("Remove #{result.gem_name} (#{result.severity})? [y/N/a/q]: ")
        case stdin.gets&.scrub&.strip&.downcase
        when "y", "yes" then selected << result
        when "a", "all" then return selected + results.drop(index)
        when "q", "quit" then return selected
        when nil
          out.puts
          return selected
        end
      end
    end

    def render_license_table(entries)
      name_width = [entries.map { |e| e.name.length }.max || 0, 4].max
      ver_width = [entries.map { |e| e.version.to_s.length }.max || 0, 7].max

      out.puts(format("%-#{name_width}s  %-#{ver_width}s  %s", "Gem", "Version", "License(s)"))
      out.puts("#{'-' * name_width}  #{'-' * ver_width}  #{'-' * 20}")

      entries.each do |entry|
        licenses = entry.licenses.empty? ? "(unknown)" : entry.licenses.join(" | ")
        out.puts(format("%-#{name_width}s  %-#{ver_width}s  %s", entry.name, entry.version || "-", licenses))
      end

      out.puts("")
      out.puts("Total: #{entries.length} #{entries.one? ? 'gem' : 'gems'}")
    end

    def license_entry_to_h(entry)
      { name: entry.name, version: entry.version, licenses: entry.licenses, source: entry.source.to_s,
        homepage: entry.homepage }
    end

    def help_text
      <<~TEXT
        gemxray [COMMAND] [OPTIONS]

        Commands:
          scan            Analyze Gemfile and report dependency findings
          clean           Interactively remove reported gems from Gemfile
          pr              Create a cleanup branch, commit, and open a GitHub PR
          why             Show what uses a gem, and which gems need it
          licenses        List licenses for all gems in the Gemfile
          init            Generate .gemxray.yml
          version         Print gemxray version

        Run "gemxray help COMMAND" to list the options of a command. Without a command, gemxray runs "scan".
      TEXT
    end
  end
end
