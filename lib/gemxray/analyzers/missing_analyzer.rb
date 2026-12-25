# frozen_string_literal: true

module GemXray
  module Analyzers
    # Under Bundler, requiring a bundled gem that is not part of the bundle raises LoadError.
    class MissingAnalyzer < Base
      # Ruby 4.0 still has cgi/escape, so only the rest of the library needs the gem.
      FULL_CGI_PATTERN = /^(?:[^#\n]|#\{)*?(?<![\w:])(?:::)?(CGI(?:\.(?:new|parse|parse_multipart|pretty|rfc1123_date)|::(?:Cookie|Session|Html\w*))\b)/.freeze

      def analyze(_gems)
        locked = gemfile_parser.locked_versions
        return [] if locked.empty?

        ruby_version = gemfile_parser.ruby_version
        bundled = missing_among(stdgems_client.bundled_gems_for(ruby_version), locked).filter_map do |name|
          feature, path = code_snapshot.required_feature([name, name.tr("-", "/")].uniq) { |candidate| provides?(name, candidate) }
          build_missing_result(name, path, "requires \"#{feature}\", which Ruby #{ruby_version} only bundles as a gem") if feature
        end
        dropped = missing_among(stdgems_client.dropped_gems_for(ruby_version) & ["cgi"], locked).filter_map do |name|
          usage, path = full_cgi_usage
          build_missing_result(name, path, "uses #{usage}, which Ruby #{ruby_version} no longer includes") if usage
        end
        bundled + dropped
      end

      private

      def missing_among(names, locked)
        (names - locked.keys).reject { |name| config.whitelisted?(name) || config.ignore_gem?(name) }
      end

      # The file benchmark/ips, for example, is part of benchmark-ips instead of benchmark.
      def provides?(name, feature)
        paths = gem_metadata_resolver.require_paths_for(name)
        paths.empty? || paths.include?(feature)
      end

      def full_cgi_usage
        return unless code_snapshot.constants.any? { |name| name.start_with?("CGI") }

        code_snapshot.files.each do |path|
          content = File.read(path, encoding: "utf-8").scrub
          next unless content.match?(FULL_CGI_PATTERN)

          content = without_strings(path) if File.extname(path) == ".rb"
          usage = content[FULL_CGI_PATTERN, 1]
          return [usage, path] if usage
        end
        nil
      end

      # Source code inside a string, such as a test fixture, is not run. Templates cannot be tokenized as Ruby.
      def without_strings(path)
        CodeScanner.tokens(path).reject { |token| token[1] == :on_tstring_content }.map { |token| token[2] }.join
      end

      def build_missing_result(name, path, problem)
        location = path.delete_prefix("#{config.project_root}/")
        detail = "#{location} #{problem} and #{File.basename(config.lockfile_path)} does not contain"
        Result.new(
          gem_name: name,
          suggestion: "Consider adding gem \"#{name}\" to Gemfile",
          reasons: [Result::Reason.new(type: :missing, detail: detail, severity: :warning)]
        )
      end
    end
  end
end
