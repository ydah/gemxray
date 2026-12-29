# frozen_string_literal: true

require "ripper"

module GemXray
  module Analyzers
    # Follows what a gem always loads, to find the libraries without which it fails.
    module LoadedLibraries
      # The names of files that differ from the name of their gem.
      LIBRARY_FILES = {
        "bigdecimal" => ["bigdecimal/util"], "drb" => ["drb/drb"], "nkf" => ["kconv"], "racc" => ["racc/parser", "racc/parser.rb"], "rexml" => ["rexml/document"]
      }.freeze

      private

      def files_of_library(name)
        [name, name.tr("-", "/"), *LIBRARY_FILES[name]].uniq
      end

      def libraries_loaded_by(name, version, features)
        native = gem_metadata_resolver.native_requires_of(name, version_requirement: version) & features
        mentioned = gem_metadata_resolver.requires_of(name, version_requirement: version).to_a & features
        return native if mentioned.empty?

        files = gem_metadata_resolver.load_paths_of(name, version_requirement: version).flat_map { |root| always_loaded_files(root, main_files(root, name, mentioned)) }
        native | (files.flat_map { |path| plain_requires(path).map(&:last) } & mentioned)
      end

      def named_files(root, name)
        [name, name.tr("-", "/")].uniq.map { |feature| "#{root}/#{feature}.rb" }
      end

      # The only file does not need the name of the gem, as in rubyzip, which has zip.rb.
      def main_files(root, name, features)
        # Rails loads most of its files on its own, some of them only for tests. Parsing more than a few of them takes long.
        return Dir.glob("#{root}/**/*.rb").select { |path| read(path).match?(/["'](?:#{Regexp.union(features)})["']/) } if UpgradeLimits::RAILS_GEMS.include?(name)

        named = named_files(root, name).select { |path| File.file?(path) }
        others = named.empty? ? Dir.glob("#{root}/*.rb") : []
        others.one? ? others : named
      end

      # The files that "require 'tidy'" and the commands load, as far as the names are plain strings.
      def always_loaded_files(root, entry_points)
        queue = entry_points.select { |path| File.file?(path) }
        loaded = queue.to_set
        until queue.empty?
          path = queue.shift
          files = plain_requires(path).map do |method, feature|
            "#{File.expand_path(feature, method == 'require' ? root : File.dirname(path)).delete_suffix('.rb')}.rb"
          end
          queue.concat((files + eager_loaded_by_zeitwerk(path)).select { |file| File.file?(file) && loaded.add?(file) })
        end
        loaded.to_a
      end

      # When Rails starts in production, it loads all files that the loaders of gems manage.
      def eager_loaded_by_zeitwerk(path)
        code = read(path).gsub(/^\s*#.*/, "")
        return [] unless code.match?(/\bZeitwerk::Loader\.for_gem(?:_extension)?\b/)

        directory = File.dirname(path)
        left_out = code.scan(/\.(?:ignore|do_not_eager_load)\b.*/).map { |call| call.scan(%r{["']\#\{__dir__\}/([^"'\#]+)["']}).flatten }
        # The other ways to name files are too many to follow.
        return [] if left_out.any?(&:empty?)

        patterns = left_out.flatten.flat_map { |name| ["#{directory}/#{name.chomp('/')}", "#{directory}/#{name.chomp('/')}/**"] }
        code_snapshot.files.select do |file|
          file.start_with?("#{path.delete_suffix('.rb')}/") && file.end_with?(".rb") && patterns.none? { |pattern| File.fnmatch?(pattern, file) }
        end
      end

      # Each "require" that runs whenever the file is loaded, and not only in a method or under a condition:
      # [["require", "faraday"], ["require_relative", "client"]]
      def plain_requires(path)
        @plain_requires ||= {}
        @plain_requires[path] ||= requires_among(Ripper.sexp(read(path))&.last)
      rescue ArgumentError
        # An unknown encoding in the magic comment.
        []
      end

      def requires_among(statements)
        # Ruby may not get to what follows a "return unless defined?(Rails)".
        reached = statements.to_a.take_while do |statement|
          !(%i[return return0 if unless if_mod unless_mod].include?(statement.first) && statement.flatten.intersect?(%i[return return0]))
        end
        reached.flat_map do |statement|
          case statement
          in [:module, _, [:bodystmt, body, nil, nil, nil]] then requires_among(body)
          in [:class, _, _, [:bodystmt, body, nil, nil, nil]] then requires_among(body)
          in [:command, [:@ident, method, _], arguments] then required_by(method, arguments)
          in [:method_add_arg, [:fcall, [:@ident, method, _]], [:arg_paren, arguments]] then required_by(method, arguments)
          else []
          end
        end
      end

      def required_by(method, arguments)
        return [] unless %w[require require_relative].include?(method)

        case arguments
        in [:args_add_block, [[:string_literal, [:string_content, [:@tstring_content, feature, _]]]], _] then [[method, feature]]
        else []
        end
      end

      def read(path)
        File.read(path, encoding: "utf-8").scrub
      end
    end
  end
end
