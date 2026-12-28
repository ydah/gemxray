# frozen_string_literal: true

require "json"
require "random/formatter"
require "rubygems/util/licenses"
require "time"

module GemXray
  module Formatters
    # A software bill of materials: https://cyclonedx.org/docs/1.6/json/
    class Cyclonedx
      ROOT = "project"
      URL_PATTERN = %r{\Ahttps?://[^\s<>"{}|\\^`]+\z}.freeze

      def initialize(gemfile_parser)
        @gemfile_parser = gemfile_parser
        @tree = gemfile_parser.dependency_tree(all_builds: true)
        @checksums = gemfile_parser.locked_checksums
      end

      # Gems without a locked version are for other platforms, so they are not a part of the project.
      def render(licenses, project_name:)
        locked = @gemfile_parser.locked_versions
        entries = licenses.select { |entry| locked.key?(entry.name) }.uniq(&:name)
        references = entries.to_h { |entry| [entry.name, "#{entry.name}@#{locked[entry.name]}"] }
        declared = @gemfile_parser.parse
        # The gems that this project develops are the project itself, so what they need belongs to it.
        own = @gemfile_parser.own_gemspecs.keys
        direct = declared.map(&:name) | own.flat_map { |name| needed_by(name) }
        production = DependencyResolver.new(@tree).installed_by(declared.reject(&:only_for_development?).map(&:name) | own)

        JSON.pretty_generate(
          "$schema": "http://cyclonedx.org/schema/bom-1.6.schema.json", bomFormat: "CycloneDX", specVersion: "1.6",
          serialNumber: "urn:uuid:#{Random.uuid}", version: 1,
          metadata: {
            timestamp: Time.now.utc.iso8601,
            tools: { components: [{ type: "application", name: "gemxray", version: VERSION }] },
            component: { type: "application", "bom-ref": ROOT, name: project_name }
          },
          components: entries.map { |entry| component(entry, locked[entry.name].to_s, references[entry.name], production.include?(entry.name)) },
          dependencies: [
            { ref: ROOT, dependsOn: references.values_at(*direct).compact },
            *references.map { |name, reference| { ref: reference, dependsOn: references.values_at(*needed_by(name)).compact } }
          ]
        )
      end

      private

      def needed_by(name)
        @tree.fetch(name, []).map(&:name).uniq
      end

      def component(entry, version, reference, in_production)
        {
          type: "library", "bom-ref": reference, name: entry.name, version: version,
          scope: in_production ? "required" : "excluded",
          hashes: ([{ alg: "SHA-256", content: @checksums[entry.name] }] if @checksums.key?(entry.name)),
          licenses: (licenses_of(entry.licenses) if entry.licenses.any?),
          purl: package_url(entry.name, version),
          externalReferences: ([{ type: "website", url: entry.homepage }] if entry.homepage.to_s.match?(URL_PATTERN))
        }.compact
      end

      # An expression has to be the only entry, and other names than those of SPDX are no "id".
      def licenses_of(names)
        return [{ expression: names.first }] if names.one? && expression?(names.first)

        names.map { |name| { license: { (Gem::Licenses::LICENSE_IDENTIFIERS.include?(name) ? :id : :name) => name } } }
      end

      def expression?(text)
        known = Gem::Licenses::LICENSE_IDENTIFIERS + Gem::Licenses::EXCEPTION_IDENTIFIERS
        text.match?(/ (?:OR|AND|WITH) /) && (text.scan(/[^\s()]+/) - %w[OR AND WITH]).all? { |name| known.include?(name.delete_suffix("+")) }
      end

      # Scanners look up vulnerabilities by this address. A gem from elsewhere must not pass for the one of the same name on RubyGems.org.
      def package_url(name, version)
        owner_repo, revision = @gemfile_parser.github_revisions[name]
        return "pkg:github/#{owner_repo.downcase}@#{revision}" if owner_repo

        "pkg:gem/#{name}@#{version}" if @gemfile_parser.from_rubygems_org?(GemEntry.new(name: name))
      end
    end
  end
end
