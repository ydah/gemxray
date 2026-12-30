# frozen_string_literal: true

module GemXray
  module Analyzers
    # Finds gems that the code uses, but that the Gemfile does not list, because another gem installs them or a change removed them.
    module UnlistedGems
      include ProductionCode

      # Those who use Rails, Sinatra, or another framework can rely on these.
      FOUNDATIONS = %w[globalid i18n rack zeitwerk].freeze
      # Gems whose names start with one of these have nothing else in common.
      COMMON_WORDS = %w[net ruby].freeze
      # These also need the gems that they use, although production may never run them.
      TASK_PATH = %r{\A/(?:config|db/seeds|lib/tasks)\b}.freeze

      private

      # The code works as long as another gem happens to install these.
      def missing_in_gemfile(gems, locked)
        listed = gems.map(&:name)
        families = listed.map { |name| family_of(name) } - COMMON_WORDS
        # Every application with Rails also has the libraries of Active Support, such as logger and tzinfo.
        frameworks = listed.intersect?(UpgradeLimits::RAILS_GEMS) ? UpgradeLimits::RAILS_GEMS + dependency_resolver.dependencies_of("activesupport") : []
        others = missing_among(locked.keys, listed + default_gems + MissingAnalyzer::TOOLS + FOUNDATIONS + frameworks).reject { |name| families.include?(family_of(name)) }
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
        installed = locked.keys.to_set
        paths = removed.any? ? production_paths | other_paths : []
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

      # Nothing in the project can load a gem that is gone, whereas gems for development may well be used in "lib".
      def other_paths
        nested = Hash.new { |known, directory| known[directory] = in_nested_project?("#{directory}/.") }
        code_snapshot.constants_by_file.keys.select do |path|
          location = path.delete_prefix(config.project_root)
          path.end_with?(".rb", ".rake", ".ru") && location != path && (location.match?(TASK_PATH) || !location.match?(DEVELOPMENT_PATH)) &&
            !CodeScanner.for_ci?(path, config.project_root) && !nested[File.dirname(path)] && !script?(path)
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

        name, path, match, line = production_use(gem_entry, uses, installed) || production_call(gem_entry, paths, installed) || macro_call(gem_entry, paths, installed)
        ["uses #{name}", place_of(path, usage: name, line: line), match] if name
      end

      # "devise :recoverable" in the body of a class. Elsewhere, a word such as "money" can be an attribute.
      def macro_call(gem_entry, paths, installed)
        name = gem_entry.name
        # production_call knows whether another gem has a method such as state_machine, too.
        return if name.include?("_") || !gem_metadata_resolver.methods_of(name, version_requirement: metadata_version(gem_entry)).include?(name)
        return if constants_of(installed).any? { |constant| constant.casecmp?(name) }

        path, line = first_unconditional_call(name, files_by_first_word(paths).fetch(name, []), :line_in_class)
        [name, path, nil, line] if path && code_snapshot.files.none? { |file| read(file).match?(/\bdef (?:self\.)?#{name}\b/) }
      end

      # Reading all files again for each gem takes seconds if a change removes Rails.
      def files_by_first_word(paths)
        @constants_lock.synchronize do
          @files_by_first_word ||= paths.each_with_object(Hash.new { |files, word| files[word] = [] }) do |path, files|
            read(path).scan(/^[ \t]+([a-z]\w*)/).flatten.uniq.each { |word| files[word] << path }
          end
        end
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
        key = MissingAnalyzer::LIBRARY_CONSTANTS.fetch(name, name.delete("-_")).downcase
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
    end
  end
end
