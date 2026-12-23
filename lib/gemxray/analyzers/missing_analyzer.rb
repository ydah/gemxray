# frozen_string_literal: true

module GemXray
  module Analyzers
    # Under Bundler, requiring a bundled gem that is not part of the bundle raises LoadError.
    class MissingAnalyzer < Base
      def analyze(_gems)
        locked = gemfile_parser.locked_versions
        return [] if locked.empty?

        ruby_version = gemfile_parser.ruby_version
        (stdgems_client.bundled_gems_for(ruby_version) - locked.keys).filter_map do |name|
          next if config.whitelisted?(name) || config.ignore_gem?(name)

          feature, path = code_snapshot.required_feature([name, name.tr("-", "/")].uniq)
          build_missing_result(name, ruby_version, feature, path) if feature
        end
      end

      private

      def build_missing_result(name, ruby_version, feature, path)
        location = path.delete_prefix("#{config.project_root}/")
        detail = "#{location} requires \"#{feature}\", which Ruby #{ruby_version} only bundles as a gem " \
                 "and #{File.basename(config.lockfile_path)} does not contain"
        Result.new(
          gem_name: name,
          suggestion: "Consider adding gem \"#{name}\" to Gemfile",
          reasons: [Result::Reason.new(type: :missing, detail: detail, severity: :warning)]
        )
      end
    end
  end
end
