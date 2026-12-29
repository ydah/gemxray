# frozen_string_literal: true

require "ripper"

module GemXray
  module Analyzers
    # Finds what the code that runs in production needs, although the Gemfile only has it for development and tests.
    module ProductionCode
      # Code that runs in production, and the ways in which it can do without a gem.
      PRODUCTION_PATHS = %w[app/ config/initializers/ config/application.rb config/environments/production.rb config/puma.rb].freeze
      DEVELOPMENT_PATH = %r{/(?:r?spec|rubocop|tests?|testing|support|factories|fixtures|fakes?|mocks?|seeds?|\w*previews?|generators|tasks|templates|dev|development)
                            (?:/|\.rb\z)|_(?:spec|test)\.rb\z|/(?:spec|test|rails)_helper\.rb\z}x.freeze
      # The code in ERB, and what follows a sign such as "=" in Haml and Slim. Comments start with "<%#".
      VIEW_CODE_PATTERNS = { ".erb" => /<%(?![#%])(.*?)%>/m, ".haml" => /^[ \t]*[\w%.#-]*[!&]?(?:==?|-)[<>]*[ \t]*(\w.*)/, ".slim" => /^[ \t]*[\w%.#-]*[!&]?(?:==?|-)[<>]*[ \t]*(\w.*)/ }.freeze
      CONDITION_PATTERN = /\bdefined\?|\bconst_defined\?|\b(?:Load|Name)Error\b|\.env\b|_ENV\b|\b(?:if|unless)\b.*\bENV\b|\bENV\b.*(?:&&|\|\||\?[ \t])|\bloaded_specs\b|\b(?:development|test|production|local)\?/.freeze

      def initialize(**)
        super
        @constants_lock = Mutex.new
      end

      private

      # Development and tests load these gems, so the code only fails after it was deployed.
      def missing_in_production(gems)
        deployed, others = gems.partition { |gem_entry| !gem_entry.only_for_development? }
        installed = dependency_resolver.installed_by(deployed.map(&:name)) | default_gems
        paths = production_paths
        uses = constants_in(paths)
        concurrent_filter_map(others) do |gem_entry|
          next if installed.include?(gem_entry.name) || skipped?(gem_entry)

          name, path, _match, line = production_use(gem_entry, uses, installed) || production_call(gem_entry, paths, installed)
          next unless name

          groups = gem_entry.groups.join(" and ")
          build_result(
            gem_entry: gem_entry, type: :missing, severity: :warning, place: place_of(path, usage: name, line: line),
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
          # "retry_count" can be a column of a table as well as a method of rspec-retry.
          search = name.delete("_").include?(gem_entry.name.downcase.delete("-_")) ? :line_of_call : :line_of_clear_call
          files = (paths + views).select { |file| code_snapshot.methods_by_file.fetch(file).include?(name) }
          path, line = first_unconditional_call(name, files, search)
          return [name, path, nil, line] if path && code_snapshot.files.none? { |file| read(file).match?(/\bdef (?:self\.)?#{name}\b/) }
        end
        nil
      end

      def production_paths
        directories = (File.directory?("#{config.project_root}/app") ? PRODUCTION_PATHS : ["lib/"]).map { |path| "#{config.project_root}/#{path}" }
        code_snapshot.constants_by_file.keys.select do |path|
          path.start_with?(*directories) && path.end_with?(".rb") && !path.delete_prefix(config.project_root).match?(DEVELOPMENT_PATH)
        end
      end

      def views
        code_snapshot.methods_by_file.keys.select do |path|
          path.start_with?("#{config.project_root}/app/") && VIEW_CODE_PATTERNS.key?(File.extname(path)) && !path.delete_prefix(config.project_root).match?(DEVELOPMENT_PATH)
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
      # The file and the line.
      def first_unconditional_call(name, files, search)
        files.each do |path|
          line = unconditional_call(name, path, search)
          return [path, line] if line
        end
        nil
      end

      def unconditional_call(name, path, search)
        content = read(path)
        return if content.match?(CONDITION_PATTERN)

        view_code = VIEW_CODE_PATTERNS[File.extname(path)]
        return send(search, Ripper.sexp(content), name) unless view_code

        arguments = /\(|[ \t]+(?!(?:if|unless|and|or)\b)[\w:"'@\[{&*]/ if search == :line_of_clear_call
        call = /\A[ \t\n=-]*(?=#{name}\b(?![ \t]*=)#{arguments})/
        content.scan(view_code) do |(code)|
          offset = Regexp.last_match.begin(1)
          start = code[call]
          return (content[0, offset + start.length].count("\n") + 1 unless rendered_conditionally?(path)) if start
        end
        nil
      rescue ArgumentError
        # An unknown encoding in the magic comment.
        nil
      end

      # render "shared/toolbar" if Rails.env.development?
      def rendered_conditionally?(path)
        partial = File.basename(path)[/\A_([^.]+)/, 1]
        return false unless partial

        @constants_lock.synchronize do
          @conditional_partials ||= views.map { |file| read(file) }.grep(CONDITION_PATTERN).flat_map { |content| content.scan(/\brender\b.*/) }
                                         .flat_map { |code| code.scan(%r{["'/]([^"'/]+)["']}).flatten }.to_set
        end.include?(partial)
      end

      def line_of_call(node, name, kinds = %i[command fcall vcall])
        return unless node.is_a?(Array)
        return node[1][2][0] if call_of?(node, name, kinds)

        first_in(node) { |child| line_of_call(child, name, kinds) }
      end

      # With arguments or a block, or in the body of a class. Anything else can be an attribute.
      def line_of_clear_call(node, name)
        line_of_call(node, name, %i[command fcall]) || line_in_class(node, name)
      end

      # In the body of a class or module, but not in its methods.
      def line_in_class(node, name, inside = false)
        return if !node.is_a?(Array) || %i[def defs].include?(node[0])
        return node[1][2][0] if inside && call_of?(node, name)

        inside ||= %i[class module].include?(node[0])
        first_in(node) { |child| line_in_class(child, name, inside) }
      end

      def first_in(node)
        node.each do |child|
          found = yield child
          return found if found
        end
        nil
      end

      def call_of?(node, name, kinds = %i[command fcall vcall])
        kinds.include?(node[0]) && node[1].is_a?(Array) && node[1][0..1] == [:@ident, name]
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
    end
  end
end
