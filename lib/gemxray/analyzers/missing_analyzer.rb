# frozen_string_literal: true

module GemXray
  module Analyzers
    # Finds code that fails because its gem is not part of the bundle, or because production does not load it.
    class MissingAnalyzer < Base
      include LoadedLibraries
      include UnlistedGems

      # Calls that need a library even if the project never requires it, because another gem used to do so.
      # Ruby 4.0 still has cgi/escape, so only the rest of cgi needs the gem.
      LIBRARY_CALLS = {
        "base64" => /Base64\.\w+code64\b/,
        "benchmark" => /Benchmark\.(?:measure|realtime|bm|bmbm)\b/,
        "bigdecimal" => /BigDecimal(?=\()/,
        "cgi" => /CGI(?:\.(?:new|parse|parse_multipart|pretty|rfc1123_date)|::(?:Cookie|Session|Html\w*))\b/,
        "csv" => /CSV\.(?:foreach|generate|generate_lines?|new|open|parse|parse_line|read|readlines|table)\b/,
        "logger" => /Logger\.new\b/,
        "ostruct" => /OpenStruct\.new\b/,
        "pstore" => /PStore\.new\b/
      }.transform_values { |call| /^(?:[^#\n]|#\{)*?(?<![\w:])(?:::)?(#{call})/ }.freeze
      LIBRARY_CONSTANTS = { "ostruct" => "OpenStruct" }.freeze
      # Code for these tools only runs in projects that have them, so gems do not declare them.
      TOOLS = %w[debug irb minitest power_assert rake rbs rdoc repl_type_completer test-unit typeprof].freeze
      # The code of a gem that its users get.
      SHIPPED_PATHS = %w[app/ lib/].freeze
      # These files cope with a library that is not there, or are for other projects.
      INDEPENDENT_PATTERN = /\b(?:Load|Name)Error\b|\bdefined\?|\bRUBY_VERSION\b/.freeze

      Gemspec = Struct.new(:file, :name, :directory, :files, :commands, :installed) do
        # Whether those who install the gem get this file.
        def ships?(path)
          location = path.delete_prefix("#{directory}/")
          location != path && (commands.include?(location) || (location.start_with?(*SHIPPED_PATHS) && (files.empty? || files.include?(location))))
        end
      end

      def analyze(gems)
        locked = gemfile_parser.locked_versions
        return [] if gemfile_parser.lockfile_problem(gems)

        in_gemspecs = gemspecs.flat_map { |gemspec| missing_in_gemspec(gemspec, locked) + undeclared_in_gemspec(gemspec, locked) }
        # Only "bundle install" is missing for those that someone has just added to the Gemfile.
        added = gemfile_parser.missing_in_lockfile(gems).map(&:name)
        from_bundle = missing_from_bundle(locked.keys + added)
        known = locked.keys + added + from_bundle.map(&:gem_name)
        from_bundle + missing_for_gems(locked, known) + in_gemspecs + missing_in_application(gems, locked, known)
      end

      private

      # The code of a gem often works together with libraries that are only installed for its tests.
      def missing_in_application(gems, locked, known)
        return [] if Dir.glob("*.gemspec", base: config.project_root).any?

        removed = config.removed_gems.to_a.reject { |gem_entry| (known + default_gems).include?(gem_entry.name) }
        missing_in_production(gems) + missing_in_gemfile(gems, locked) + still_needed(removed, locked)
      end

      def missing_from_bundle(installed)
        ruby_version = gemfile_parser.ruby_version
        no_longer_included = "which Ruby #{ruby_version} no longer includes"
        missing_among(separate_gems, installed).filter_map do |name|
          state = dropped?(name) || name == "cgi" ? no_longer_included : "which Ruby #{ruby_version} only bundles as a gem"
          feature, path = required_library(name, only: ->(file) { !script?(file) })
          next build_missing_result(name, place_of(path, feature: feature), "requires \"#{feature}\", #{state}") if feature

          usage, path = library_call(name)
          build_missing_result(name, place_of(path, usage: usage), "uses #{usage}, #{state}", required: false) if usage
        end
      end

      # The gems that Bundler only finds in the bundle.
      def separate_gems
        stdgems_client.bundled_gems_for(gemfile_parser.ruby_version) + stdgems_client.dropped_gems_for(gemfile_parser.ruby_version)
      end

      def dropped?(name)
        stdgems_client.dropped_gems_for(gemfile_parser.ruby_version).include?(name)
      end

      # Many gems require libraries that their Ruby had, such as jwt 2.7 and base64, and no longer load with a newer one.
      # With the current Ruby, the project would not start, so this only matters for another one.
      def missing_for_gems(locked, installed)
        return [] unless config.ruby_version

        libraries = (missing_among(separate_gems, installed) - TOOLS - %w[cgi]).flat_map { |name| files_of_library(name).map { |feature| [feature, name] } }.to_h
        # They change together with Rails.
        locked = locked.except(*UpgradeLimits::RAILS_GEMS) if config.rails_version
        versions = locked.reject { |name, _version| gemfile_parser.local?(GemEntry.new(name: name)) }.transform_values(&:to_s)
        gem_metadata_resolver.inspect_installed(versions)
        needs = concurrent_filter_map(versions.to_a) do |name, version|
          libraries.values_at(*libraries_loaded_by(name, version, libraries.keys)).uniq.map { |library| [library, name] }
        end
        needs.flatten(1).group_by(&:first).map do |library, pairs|
          names = pairs.map(&:last)
          # All gems of Rails need it, and a newer one declares it for them.
          names -= UpgradeLimits::RAILS_GEMS - ["activesupport"] if names.include?("activesupport")
          result_for_gems(library, versions.slice(*names))
        end
      end

      def result_for_gems(library, users)
        ruby = "Ruby #{gemfile_parser.ruby_version}"
        listed = users.first(MAX_LISTED_LIMITS).map { |user| user.join(" ") }
        listed << "#{users.length - listed.length} more" if users.length > listed.length
        state = dropped?(library) ? "#{ruby} no longer includes" : "#{ruby} only bundles as a gem"
        name, version = users.first
        fixes = users.one? ? upgrade_index.versions_needing(name, Gem::Version.new(version), library) : []
        if name == "activesupport"
          name = "Rails"
          # Rails 7.0.9 only exists in parts.
          fixes &= upgrade_index.versions_meeting("rails", Gem::Requirement.default)
        end
        Result.new(
          gem_name: library,
          suggestion: ["Add gem \"#{library}\" to the Gemfile#{add_command(library)}", ("or update #{name} to #{fixes.min}, which installs it" if fixes.any?)].compact.join(", "),
          reasons: [Result::Reason.new(
            type: :missing, severity: :warning,
            detail: "#{listed.join(', ')} #{users.one? ? 'requires' : 'require'} it, which #{state} and #{File.basename(config.lockfile_path)} does not contain"
          )]
        )
      end

      # The Gemfile lists these gems, but those who install the gem of this project do not get them.
      def missing_in_gemspec(gemspec, locked)
        ruby_version = gemfile_parser.ruby_version
        names = separate_gems - TOOLS - gemspec.installed.to_a
        (names & locked.keys).filter_map do |name|
          next if config.whitelisted?(name) || config.ignore_gem?(name)

          feature, path = required_library(name, only: ->(file) { gemspec.ships?(file) && !independent?(file) })
          usage, path = library_call(name, only: gemspec.method(:ships?)) unless feature
          next unless path

          problem = feature ? "requires \"#{feature}\"" : "uses #{usage}"
          build_missing_result(name, place_of(path, feature: feature, usage: usage), "#{problem}, which Ruby #{ruby_version} does not include", lacking: "#{gemspec.file} does not declare", required: !feature.nil?)
        end
      end

      # Other gems that only the Gemfile installs. Many files are for those who have such a gem, as in "require 'tidy/rspec'",
      # so only what the gem always loads counts.
      def undeclared_in_gemspec(gemspec, locked)
        # The names settle most of them, so that no other gem has to be inspected or even downloaded.
        known = (gemspec.installed.to_a + default_gems).flat_map { |name| [name, name.tr("-", "/")] }.to_set
        root = "#{gemspec.directory}/lib"
        entry_points = named_files(root, gemspec.name) + gemspec.commands.map { |command| "#{gemspec.directory}/#{command}" }
        requires = always_loaded_files(root, entry_points).select { |path| gemspec.ships?(path) }.flat_map do |path|
          features = plain_requires(path).filter_map { |method, feature| feature if method == "require" }
          features.reject { |feature| prefixes_of(feature, "/").any? { |prefix| known.include?(prefix) } }.map { |feature| [feature, path] }
        end
        return [] if requires.empty?

        others = locked.except(*gemspec.installed, *default_gems, *separate_gems)
        provided = concurrent_filter_map(locked.slice(*gemspec.installed).to_a) { |name, version| features(name, version) }.flatten.to_set
        concurrent_filter_map(others.to_a) do |name, version|
          next if config.whitelisted?(name) || config.ignore_gem?(name)

          own = features(name, version)
          feature, path = requires.find { |required, _file| own.include?(required) && !provided.include?(required) }
          build_missing_result(name, place_of(path, feature: feature), "requires \"#{feature}\", which only the Gemfile installs", lacking: "#{gemspec.file} does not declare") if feature
        end
      end

      def features(name, version)
        gem_metadata_resolver.require_paths_for(name, version_requirement: version.to_s)
      end

      # The gemspecs of the project, and what comes with their gems. With several gems in a directory, nobody knows whose code a file is.
      def gemspecs
        @gemspecs ||= gemfile_parser.own_gemspecs.group_by { |_name, path| File.dirname(path) }.filter_map do |directory, own|
          next unless own.one? && Dir.glob("*.gemspec", base: directory).one?

          name, path = own.first
          # The lockfile does not have the dependencies that were just added.
          declared = read(path).scan(GemfileParser::RUNTIME_DEPENDENCY_PATTERN).flatten
          installed = dependency_resolver.installed_by([name] + declared) | declared
          Gemspec.new(path.delete_prefix("#{config.project_root}/"), name, directory, gemfile_parser.files_of(name), gemfile_parser.commands_of(name), installed)
        end
      end

      # "components/billing/lib/billing.rb" belongs to components/billing/billing.gemspec, if the Gemfile uses that.
      def gemspec_of_component(location)
        directory = location[%r{\A(.+?)/(?:#{SHIPPED_PATHS.join('|')})}, 1]
        files = directory ? Dir.glob("#{directory}/*.gemspec", base: config.project_root) : []
        files.first if files.one? && gemfile_parser.local?(GemEntry.new(name: File.basename(files.first, ".gemspec")))
      end

      def missing_among(names, installed)
        (names - installed).reject { |name| config.whitelisted?(name) || config.ignore_gem?(name) }
      end

      # The file benchmark/ips, for example, is part of benchmark-ips instead of benchmark.
      def provides?(name, feature)
        paths = gem_metadata_resolver.require_paths_for(name)
        paths.empty? || paths.include?(feature)
      end

      def required_library(name, only:)
        # Ruby 4.0 still loads a part of it.
        return if name == "cgi"

        code_snapshot.required_feature(files_of_library(name), only: only) { |candidate| provides?(name, candidate) }
      end

      def library_call(name, only: nil)
        pattern = LIBRARY_CALLS[name]
        return unless pattern

        files_by_namespace.fetch(LIBRARY_CONSTANTS.fetch(name, name).downcase, []).each do |path|
          next if (only && !only.call(path)) || independent?(path)

          usage = code_in(path)[pattern, 1]
          next if usage.nil? || in_module_of_gem?(path) || (name != "cgi" && defined_in_project?(usage[/\A\w+/]))

          return optional?(name) ? nil : [usage, path]
        end
        nil
      end

      # { "csv" => ["app/models/report.rb"] } for CSV::Row
      def files_by_namespace
        @files_by_namespace ||= code_snapshot.constants_by_file.each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |(path, constants), files|
          constants.map { |constant| constant[/\A\w+/].to_s.downcase }.uniq.each { |namespace| files[namespace] << path }
        end
      end

      def independent?(path)
        CodeScanner.for_ci?(path, config.project_root) || path.match?(%r{/generators/.*/templates/}) || read(path).match?(INDEPENDENT_PATTERN) || script?(path)
      end

      # Scripts may run without Bundler, except for the commands of a gem.
      def script?(path)
        read(path).start_with?("#!") && gemspecs.none? { |gemspec| gemspec.ships?(path) }
      end

      # Whether a file requires the library, but copes with an error.
      def optional?(name)
        code_snapshot.requires.include?(name) && code_snapshot.files.any? do |file|
          content = read(file)
          content.match?(/\b(?:Load|Name)Error\b/) && content.match?(/\brequire[ (]+["']#{name}["']/)
        end
      end

      # In "module SemanticLogger", Logger is the one of that gem.
      def in_module_of_gem?(path)
        names = read(path).scan(/^[ \t]*(?:module|class)[ \t]+(\w+)/).flatten.map(&:downcase)
        gemfile_parser.locked_versions.keys.any? do |name|
          names.include?(name.delete("_-")) && !gemfile_parser.local?(GemEntry.new(name: name))
        end
      end

      # Source code inside a string, such as a test fixture, is not run. Templates cannot be tokenized as Ruby.
      def code_in(path)
        extension = File.extname(path)
        return read(path) if %w[.haml .slim].include?(extension)
        return read(path).scan(CodeScanner::ERB_PATTERN).join("\n") unless extension.empty? || CodeScanner::RUBY_EXTENSIONS.include?(extension)

        CodeScanner.tokens(path).reject { |token| %i[on_tstring_content on_comment on_embdoc].include?(token[1]) }.map { |token| token[2] }.join
      end

      # Unlike other commands of Bundler, this one has no option for another Gemfile.
      def add_command(name, groups = [])
        " (bundle add #{name}#{" --group #{groups.join(',')}" if groups.any?})" unless GemXray.gemfile_option(gemfile_parser.gemfile_path)
      end

      # This loads the gems of the Gemfile, but not what a gemspec declares.
      def loads_bundle?
        (Dir.glob("#{config.project_root}/config/application.rb") + code_snapshot.files).any? { |path| read(path).include?("Bundler.require") }
      end

      # The first line that names it. Without one, such as when a call spans several lines, the file has to do.
      def place_of(path, feature: nil, usage: nil, line: nil)
        return Result::Location.new(path, line) if line

        pattern = feature ? /\b(?:require|autoload)\b.*["']#{Regexp.escape(feature)}["']/ : /(?<!\w)(?<!\w::)#{Regexp.escape(usage)}(?!\w)/
        lines = read(path).lines
        numbers = (1..lines.length).select { |number| !lines[number - 1].match?(/\A\s*#/) && lines[number - 1].match?(pattern) }
        numbers = [*code_lines(lines, numbers, pattern), *numbers] if numbers.length > 1
        Result::Location.new(path, numbers.first)
      end

      # Without those that only have the name in a string, a symbol, or a comment.
      def code_lines(lines, numbers, pattern)
        tokens = Ripper.lex(lines.join)
        words = tokens.each_cons(2).filter_map { |(_, before), (position, type)| position if %i[on_const on_ident].include?(type) && before != :on_symbeg }.to_set
        numbers.select do |number|
          lines[number - 1].to_enum(:scan, pattern).any? { words.include?([number, Regexp.last_match.pre_match.bytesize]) }
        end
      rescue ArgumentError
        []
      end

      def build_missing_result(name, place, problem, lacking: "#{File.basename(config.lockfile_path)} does not contain", required: true)
        path = place.path
        location = path.delete_prefix("#{config.project_root}/")
        detail = "#{location} #{problem} and #{lacking}"
        suggestion = "Consider adding gem \"#{name}\" to Gemfile#{add_command(name)}"
        gemspec = gemspecs.find { |candidate| candidate.ships?(path) } unless TOOLS.include?(name)
        if gemspec
          suggestion = "Consider adding the dependency \"#{name}\" to #{gemspec.file}, because those who install your gem need it, too"
        elsif (file = gemspec_of_component(location))
          suggestion = "Consider adding the dependency \"#{name}\" to #{file}"
        end
        unless required || code_snapshot.requires.include?(name) || (gemspec.nil? && file.nil? && loads_bundle?)
          suggestion += "; also add require \"#{name}\" to #{path.end_with?('.rb') ? location : 'your code'}, which never loads it"
        end
        Result.new(
          gem_name: name,
          suggestion: suggestion,
          reasons: [Result::Reason.new(type: :missing, detail: detail, severity: :warning, place: place)]
        )
      end
    end
  end
end
