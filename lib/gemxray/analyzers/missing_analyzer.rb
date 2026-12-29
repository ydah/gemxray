# frozen_string_literal: true

require "ripper"

module GemXray
  module Analyzers
    # Finds code that fails because its gem is not part of the bundle, or because production does not load it.
    class MissingAnalyzer < Base
      include LoadedLibraries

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
      # Those who use Rails, Sinatra, or another framework can rely on these.
      FOUNDATIONS = %w[globalid i18n rack zeitwerk].freeze
      # Gems whose names start with one of these have nothing else in common.
      COMMON_WORDS = %w[net ruby].freeze
      # The code of a gem that its users get.
      SHIPPED_PATHS = %w[app/ lib/].freeze
      # These files cope with a library that is not there, or are for other projects.
      INDEPENDENT_PATTERN = /\b(?:Load|Name)Error\b|\bdefined\?|\bRUBY_VERSION\b/.freeze

      # Code that runs in production, and the ways in which it can do without a gem.
      PRODUCTION_PATHS = %w[app/ config/initializers/ config/application.rb config/environments/production.rb config/puma.rb].freeze
      DEVELOPMENT_PATH = %r{/(?:r?spec|rubocop|tests?|testing|support|factories|fixtures|fakes?|mocks?|seeds?|\w*previews?|generators|tasks|templates|dev|development)
                            (?:/|\.rb\z)|_(?:spec|test)\.rb\z|/(?:spec|test|rails)_helper\.rb\z}x.freeze
      CONDITION_PATTERN = /\bdefined\?|\bconst_defined\?|\b(?:Load|Name)Error\b|\.env\b|_ENV\b|\b(?:if|unless)\b.*\bENV\b|\bENV\b.*(?:&&|\|\||\?[ \t])|\bloaded_specs\b|\b(?:development|test|production|local)\?/.freeze

      Gemspec = Struct.new(:file, :name, :directory, :files, :commands, :installed) do
        # Whether those who install the gem get this file.
        def ships?(path)
          location = path.delete_prefix("#{directory}/")
          location != path && (commands.include?(location) || (location.start_with?(*SHIPPED_PATHS) && (files.empty? || files.include?(location))))
        end
      end

      def initialize(**)
        super
        @constants_lock = Mutex.new
      end

      def analyze(gems)
        locked = gemfile_parser.locked_versions
        return [] if gemfile_parser.lockfile_problem(gems)

        in_gemspecs = gemspecs.flat_map { |gemspec| missing_in_gemspec(gemspec, locked) + undeclared_in_gemspec(gemspec, locked) }
        # Only "bundle install" is missing for those that someone has just added to the Gemfile.
        added = gemfile_parser.missing_in_lockfile(gems).map(&:name)
        from_bundle = missing_from_bundle(locked.keys + added)
        from_bundle + missing_for_gems(locked, locked.keys + added + from_bundle.map(&:gem_name)) + in_gemspecs + missing_in_production(gems) + missing_in_gemfile(gems, locked) +
          still_needed(config.removed_gems.to_a.reject { |gem_entry| (locked.keys + added + from_bundle.map(&:gem_name) + default_gems).include?(gem_entry.name) }, locked)
      end

      private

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

      # The code works as long as another gem happens to install these.
      def missing_in_gemfile(gems, locked)
        return [] if Dir.glob("*.gemspec", base: config.project_root).any?

        listed = gems.map(&:name)
        families = listed.map { |name| family_of(name) } - COMMON_WORDS
        # Every application with Rails also has the libraries of Active Support, such as logger and tzinfo.
        frameworks = listed.intersect?(UpgradeLimits::RAILS_GEMS) ? UpgradeLimits::RAILS_GEMS + dependency_resolver.dependencies_of("activesupport") : []
        others = missing_among(locked.keys, listed + default_gems + TOOLS + FOUNDATIONS + frameworks).reject { |name| families.include?(family_of(name)) }
        deployed = dependency_resolver.installed_by(gems.reject(&:only_for_development?).map(&:name))
        others.filter_map do |name|
          uses = [unlisted_require(name, locked.fetch(name)), unlisted_constant(name)].compact
          chain = path_to(GemEntry.new(name: name), gems) if uses.any?
          next unless chain

          in_production = uses.find { |_use, place| production_paths.include?(place.path) } unless deployed.include?(name)
          next undeployed_result(name, *in_production, chain) if in_production

          # Production does not need what only a gem for tests installs.
          groups = deployed.include?(name) ? [] : gems.find { |gem_entry| gem_entry.name == chain.first }.groups
          target = groups.any? ? "the group#{'s' if groups.length > 1} #{groups.join(' and ')} in Gemfile" : "Gemfile"
          unlisted_result(
            name, uses.first.last, :info, "#{uses.first.first}, which the Gemfile does not list (installed through #{chain.join(' -> ')})",
            "Consider adding gem \"#{name}\" to #{target}#{how_to_add(GemEntry.new(name: name), groups)}, so that your code still works if #{chain[-2]} no longer needs it"
          )
        end
      end

      # Gems that a change took out of the bundle.
      def still_needed(removed, locked)
        return [] if Dir.glob("*.gemspec", base: config.project_root).any?

        installed = locked.keys.to_set
        paths = removed.any? ? production_paths : []
        uses = constants_in(paths)
        found = concurrent_filter_map(removed.reject { |gem_entry| skipped?(gem_entry) }) do |gem_entry|
          use = use_of_removed(gem_entry, uses, paths, installed)
          [gem_entry, *use] if use
        end
        most_specific(found).map do |gem_entry, use, place|
          unlisted_result(
            gem_entry.name, place, :warning, "#{use}, but #{File.basename(config.lockfile_path)} no longer contains the gem",
            "Add gem \"#{gem_entry.name}\" to Gemfile#{how_to_add(gem_entry)}, or remove the code that needs it"
          )
        end
      end

      # Aws::S3 is a use of aws-sdk-s3, although aws-sdk-core and others that it installs have a part of the name, too.
      def most_specific(found)
        found.reject.with_index do |(*, match), index|
          match && found.each_with_index.any? { |(*, other), position| other&.start_with?("#{match}::") || (other == match && position < index) }
        end
      end

      # What the code uses, the place, and which constant of the gem that is.
      # The name of the gem settles most of them, so that nobody has to inspect or download it.
      def use_of_removed(gem_entry, uses, paths, installed)
        use, place = unlisted_require(gem_entry.name) || unlisted_constant(gem_entry.name)
        return (provided_by_others?(use, installed) ? nil : [use, place, use[/\Auses (.+)/, 1]]) if place

        name, path, match = production_use(gem_entry, uses, installed) || production_call(gem_entry, paths, installed)
        ["uses #{name}", place_of(path, usage: name), match] if name
      end

      # kt-paperclip, for example, has the constants and files of paperclip.
      def provided_by_others?(use, names)
        name = use[/"(.+)"/, 1]
        name ? names_in(names, :require_paths_for).include?(name) : constants_of(names).include?(use.delete_prefix("uses "))
      end

      def undeployed_result(name, use, place, chain)
        unlisted_result(
          name, place, :warning, "#{use}, but the Gemfile only installs the gem for development and test (through #{chain.join(' -> ')}), so production does not have it",
          "Add gem \"#{name}\" to Gemfile#{how_to_add(GemEntry.new(name: name))}, or use it only where it is installed"
        )
      end

      def unlisted_result(name, place, severity, problem, suggestion)
        detail = "#{place.path.delete_prefix("#{config.project_root}/")} #{problem}"
        Result.new(gem_name: name, suggestion: suggestion, reasons: [Result::Reason.new(type: :missing, severity: severity, place: place, detail: detail)])
      end

      # "bundle add" takes a gem from RubyGems.org, where someone else can have published another one with the name of a private gem.
      def how_to_add(gem_entry, groups = [])
        return add_command(gem_entry.name, groups) if gemfile_parser.from_rubygems_org?(gem_entry)

        ", with its own source instead of RubyGems.org"
      end

      # Without a +version+, all paths that start with the name of the gem count.
      def unlisted_require(name, version = nil)
        libraries = [name, name.tr("-", "/"), name.tr("-", "_")].uniq
        return unless code_snapshot.require_used?(libraries)

        feature, path = code_snapshot.required_feature(libraries, only: ->(file) { !script?(file) && !in_nested_project?(file) }) do |candidate|
          version.nil? || features(name, version).include?(candidate)
        end
        ["requires \"#{feature}\"", place_of(path, feature: feature)] if feature
      end

      # Only constants with the name of the gem, such as Faraday, because nobody has to inspect or download the gem for these.
      def unlisted_constant(name)
        key = LIBRARY_CONSTANTS.fetch(name, name.delete("-_")).downcase
        files_by_namespace.fetch(key, []).each do |path|
          next if !path.end_with?(".rb") || path.delete_prefix(config.project_root).match?(DEVELOPMENT_PATH)

          constant = code_snapshot.constants_by_file.fetch(path).map { |candidate| candidate[/\A\w+/].to_s }.find { |candidate| candidate.casecmp?(key) }
          next unless constant && used_unconditionally?(constant, path) && !in_nested_project?(path)

          return defined_in_project?(constant) ? nil : ["uses #{constant}", place_of(path, usage: constant)]
        end
        nil
      end

      # The gemspec of an engine, or the Gemfile of a tool, lists what the code next to it needs.
      def in_nested_project?(path)
        directories = File.dirname(path.delete_prefix("#{config.project_root}/")).split("/")
        prefixes_of(directories.join("/"), "/").any? { |directory| directory != "." && Dir.glob("#{directory}/{*.gemspec,Gemfile,gems.rb}", base: config.project_root).any? }
      end

      # "aws-sdk-s3" and "aws-sdk-core" belong together.
      def family_of(name)
        name[/\A[^-_]+/]
      end

      # Development and tests load these gems, so the code only fails after it was deployed.
      def missing_in_production(gems)
        # The code of a gem often works together with libraries that are only installed for its tests.
        return [] if Dir.glob("*.gemspec", base: config.project_root).any?

        deployed, others = gems.partition { |gem_entry| !gem_entry.only_for_development? }
        installed = dependency_resolver.installed_by(deployed.map(&:name)) | default_gems
        paths = production_paths
        uses = constants_in(paths)
        concurrent_filter_map(others) do |gem_entry|
          next if installed.include?(gem_entry.name) || skipped?(gem_entry)

          name, path = production_use(gem_entry, uses, installed) || production_call(gem_entry, paths, installed)
          next unless name

          groups = gem_entry.groups.join(" and ")
          build_result(
            gem_entry: gem_entry, type: :missing, severity: :warning, place: place_of(path, usage: name),
            detail: "#{path.delete_prefix("#{config.project_root}/")} uses #{name}, but the Gemfile has the gem only for #{groups}, so production does not load it",
            suggestion: "Move gem \"#{gem_entry.name}\" out of the group#{'s' if gem_entry.groups.length > 1} #{groups}, or use it only where it is installed"
          )
        end
      end

      def production_use(gem_entry, uses, installed)
        own = main_constants_of(gem_entry).to_set
        namespaces = own.map { |name| name[/\A\w+/] }.uniq & uses.keys
        return if namespaces.empty?

        # carrierwave-aws adds to classes of carrierwave.
        shared = constants_of(dependency_resolver.installed_by([gem_entry.name]) - [gem_entry.name])
        namespaces.each do |namespace|
          # Several gems share a namespace such as Aws, so the longest name decides: Aws::SQS
          matches = uses.fetch(namespace).filter_map do |use|
            match = prefixes_of(use.first).find { |prefix| own.include?(prefix) }
            [match, use] if match && !shared.include?(match)
          end
          match, use = matches.sort_by.with_index { |(match, _use), index| [-match.length, index] }.find do |match, (_constant, path)|
            used_unconditionally?(namespace, path) && !deployed_constants(installed).include?(match)
          end
          return [*use, match] if use && !defined_in_project?(namespace)
        end
        nil
      end

      # Calls such as "has_ancestry" and "acts_as_list scope: :list" in a class.
      def production_call(gem_entry, paths, installed)
        methods = gem_metadata_resolver.characteristic_methods_for(gem_entry.name, version_requirement: metadata_version(gem_entry))
        methods = methods.select { |name| code_snapshot.method_names.include?(name) }
        return if methods.empty?

        # sidekiq-unique-jobs adds to methods of sidekiq.
        shared = names_in(dependency_resolver.installed_by([gem_entry.name]) - [gem_entry.name], :methods_of)
        (methods - shared.to_a - deployed_methods(installed).to_a).each do |name|
          path = paths.find { |file| code_snapshot.methods_by_file.fetch(file).include?(name) && called_unconditionally?(name, file) }
          return [name, path] if path && code_snapshot.files.none? { |file| read(file).match?(/\bdef (?:self\.)?#{name}\b/) }
        end
        nil
      end

      def production_paths
        directories = (File.directory?("#{config.project_root}/app") ? PRODUCTION_PATHS : ["lib/"]).map { |path| "#{config.project_root}/#{path}" }
        code_snapshot.constants_by_file.keys.select do |path|
          path.start_with?(*directories) && path.end_with?(".rb") && !path.delete_prefix(config.project_root).match?(DEVELOPMENT_PATH)
        end
      end

      # Maps each namespace to its constants and the files that use them: "Aws" => [["Aws::SQS", "app/models/queue.rb"]]
      def constants_in(paths)
        paths.flat_map { |path| code_snapshot.constants_by_file.fetch(path).map { |constant| [constant, path] } }
             .group_by { |constant, _path| constant[/\A\w+/] }
      end

      # "A::B::C" => ["A::B::C", "A::B", "A"]
      def prefixes_of(name, separator = "::")
        parts = name.split(separator)
        parts.length.downto(1).map { |length| parts.first(length).join(separator) }
      end

      def deployed_constants(installed)
        @constants_lock.synchronize { (@deployed_constants ||= {})[installed] ||= constants_of(installed) }
      end

      def deployed_methods(installed)
        @constants_lock.synchronize { (@deployed_methods ||= {})[installed] ||= names_in(installed, :methods_of) }
      end

      def constants_of(gem_names)
        names_in(gem_names, :constant_candidates_for)
      end

      def names_in(gem_names, kind)
        # Default gems that the lockfile lacks would be looked up on RubyGems.
        locked = gemfile_parser.locked_versions.slice(*gem_names)
        concurrent_filter_map(locked.to_a) do |name, version|
          gem_metadata_resolver.public_send(kind, name, version_requirement: version.to_s)
        end.flatten(1).to_set
      end

      # The name can also be a part of a string.
      def used_unconditionally?(name, path)
        !read(path).match?(CONDITION_PATTERN) && CodeScanner.tokens(path).any? { |token| token[1..2] == [:on_const, name] }
      end

      # Only the syntax tree tells a call without a receiver from a variable.
      def called_unconditionally?(name, path)
        content = read(path)
        !content.match?(CONDITION_PATTERN) && calls?(Ripper.sexp(content), name)
      rescue ArgumentError
        # An unknown encoding in the magic comment.
        false
      end

      def calls?(node, name)
        return false unless node.is_a?(Array)

        (%i[command fcall vcall].include?(node[0]) && node[1].is_a?(Array) && node[1][0..1] == [:@ident, name]) ||
          node.any? { |child| calls?(child, name) }
      end

      def defined_in_project?(name)
        definition = /\b(?:class|module)[ \t]+(?:\w+::)*#{name}\b|\b#{name}[ \t]*=(?![=~>])/
        code_snapshot.constants_by_file.any? do |file, constants|
          # The initializer of a gem usually has the name of the gem.
          next true if File.basename(file, ".rb").delete("_").casecmp?(name) && !file.include?("/config/")

          # Opening thousands of files takes much longer than looking at the constants that the scan has found in them.
          constants.any? { |constant| constant.include?(name) } && read(file).match?(definition)
        end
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
      def place_of(path, feature: nil, usage: nil)
        pattern = feature ? /\b(?:require|autoload)\b.*["']#{Regexp.escape(feature)}["']/ : /(?<!\w)(?<!\w::)#{Regexp.escape(usage)}(?!\w)/
        index = read(path).each_line.find_index { |line| !line.match?(/\A\s*#/) && line.match?(pattern) }
        Result::Location.new(path, index && (index + 1))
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
