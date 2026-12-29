# frozen_string_literal: true

module GemXray
  module Analyzers
    class Base
      include Concurrent

      AUTOLOADED_GEMS = %w[
        bootsnap devise sidekiq sidekiq-cron delayed_job_active_record good_job
        letter_opener_web rack-mini-profiler spring sprockets-rails turbo-rails
        stimulus-rails importmap-rails propshaft web-console solid_queue
        solid_cache solid_cable tzinfo-data
      ].freeze
      # Rails loads these as well, but all they do is to render files with these extensions.
      TEMPLATE_GEMS = {
        "axlsx_rails" => ".axlsx", "caxlsx_rails" => ".axlsx", "coffee-rails" => ".coffee", "haml" => ".haml", "haml-rails" => ".haml",
        "hamlit" => ".haml", "hamlit-rails" => ".haml", "jb" => ".jb", "jbuilder" => ".jbuilder", "mjml-rails" => ".mjml",
        "rabl" => ".rabl", "rabl-rails" => ".rabl", "slim" => ".slim", "slim-rails" => ".slim"
      }.freeze
      # They do nothing until the application calls them either.
      CALLED_GEMS = %w[
        active_model_serializers active_storage_validations activeadmin acts-as-taggable-on administrate ahoy_matey audited
        breadcrumbs_on_rails carrierwave doorkeeper draper flipper geocoder globalize graphql gretel inline_svg invisible_captcha
        kaminari kaminari-actionview kaminari-activerecord kaminari-core meta-tags money-rails paper_trail pg_search phlex-rails
        phonelib pundit recaptcha rolify searchkick simple_form statesman store_model validates_timeliness view_component wicked_pdf
        will_paginate
      ].freeze
      MAX_LISTED_LIMITS = 3
      MAX_DEPTH_OF_NEEDS = 3
      OVERRIDE = "the override in the Gemfile"

      # Reasons why the results may be incomplete.
      attr_reader :warnings

      def initialize(config:, gemfile_parser:, code_snapshot: nil, dependency_resolver: nil, stdgems_client: nil,
                     rails_knowledge: nil, gem_metadata_resolver: GemMetadataResolver.new, http: HttpClient.new)
        @config = config
        @gemfile_parser = gemfile_parser
        @code_snapshot = code_snapshot
        @dependency_resolver = dependency_resolver
        @stdgems_client = stdgems_client
        @rails_knowledge = rails_knowledge
        @gem_metadata_resolver = gem_metadata_resolver
        @http = http
        @warnings = []
      end

      private

      attr_reader :config, :gemfile_parser, :code_snapshot, :dependency_resolver, :stdgems_client, :rails_knowledge,
                  :gem_metadata_resolver, :http

      def skipped?(gem_entry)
        config.whitelisted?(gem_entry.name) || config.ignore_gem?(gem_entry.name)
      end

      # Gem metadata may require downloading the package, so it is consulted last.
      def used_directly?(gem_entry)
        code_snapshot.require_used?(require_candidates(gem_entry)) ||
          code_snapshot.mentioned?(gem_entry.name) ||
          code_snapshot.called?(gem_entry.name) ||
          used_through_package?(gem_entry.name, metadata_version(gem_entry))
      end

      def used_through_package?(gem_name, version)
        constants = gem_metadata_resolver.constant_candidates_for(gem_name, version_requirement: version)
        executables = gem_metadata_resolver.executables_for(gem_name, version_requirement: version)
        methods = gem_metadata_resolver.characteristic_methods_for(gem_name, version_requirement: version)
        # Validators are found by their own name, whichever module they are in.
        validators = constants.filter_map { |name| name[/::(\w+Validator)\z/, 1] }
        code_snapshot.constant_used?(constants + validators) ||
          code_snapshot.method_names.intersect?(methods.to_set) ||
          code_snapshot.matchers.intersect?(gem_metadata_resolver.methods_of(gem_name, version_requirement: version).to_set) ||
          executables.any? { |name| code_snapshot.runs?(name) } ||
          code_snapshot.requires.intersect?(
            gem_metadata_resolver.require_paths_for(gem_name, version_requirement: version).to_set
          )
      end

      # Gems can add to constants of others, such as TZInfo in icalendar. Their own have the name of the gem or hold most of its code.
      def main_constants_of(gem_entry)
        constants = gem_metadata_resolver.constant_candidates_for(gem_entry.name, version_requirement: metadata_version(gem_entry))
        namespaces = constants.group_by { |name| name[/\A\w+/].downcase }
        largest = namespaces.max_by { |_name, members| members.length }&.first
        name = gem_entry.name.downcase.delete("-_")
        namespaces.select { |namespace, _members| namespace == largest || name.start_with?(namespace) }.values.flatten
      end

      def default_gems
        stdgems_client ? stdgems_client.default_gems_for(gemfile_parser.ruby_version) : []
      end

      # Tells which entry of the Gemfile brings in a gem that is only installed as a dependency.
      def with_path(result, gem_entry, gems)
        path = path_to(gem_entry, gems)
        return result unless path

        reason = result.reasons.first
        result.add_reason(type: reason.type, severity: reason.severity, detail: "installed through #{path.join(' -> ')}")
      end

      # Entries outside development and test come first, because they show that production is affected.
      def path_to(gem_entry, gems)
        return if gem_entry.line_number || dependency_resolver.nil? || gems.any? { |direct| direct.name == gem_entry.name }

        [gems.reject(&:development_group?), gems].each do |entries|
          path = dependency_resolver.find_parent(target: gem_entry.name, roots: entries.map(&:name), max_depth: Float::INFINITY)
          return path[:gems] if path
        end
        nil
      end

      # What the Gemfile and the locked gems allow, starting with direct entries.
      def requirements_on(gem_name, gems)
        declared = gems.select { |entry| entry.name == gem_name && entry.version }
                       .to_h { |entry| ["the Gemfile", Gem::Requirement.new(entry.version.split(","))] }
        parents = (dependency_resolver&.requirements_on(gem_name) || {})
                  .transform_keys { |parent| gemfile_parser.replaced?(parent, gem_name) ? OVERRIDE : parent }
        overridden(gem_name, declared.merge(parents.slice(*gems.map(&:name)), parents))
      end

      # A version in "override" replaces all requirements. Other values, such as :ignore_upper, change each of them.
      def overridden(gem_name, requirements)
        override = gemfile_parser.version_override(gem_name)
        return requirements unless override
        return { OVERRIDE => override.apply_to(nil) } if override.operation.is_a?(String)

        requirements.transform_values { |requirement| override.apply_to(requirement) }
      end

      # The requirements that rule all these versions out and that Bundler cannot change by updating the gem that has them.
      # ponytail: looks at the entry of that gem in the Gemfile, but not at what limits it elsewhere.
      def lasting(requirements, names, versions, gems)
        requirements.reject { |_source, requirement| versions.any? { |version| requirement.satisfied_by?(version) } }.filter_map do |source, requirement|
          gem_entry = gems.find { |entry| entry.name == source } || GemEntry.new(name: source)
          locked = gemfile_parser.resolved_version(source)
          next [source, requirement] if locked.nil? || !gemfile_parser.from_rubygems_org?(gem_entry)

          newer = upgrade_index.versions_allowing(source, Gem::Version.new(locked), names, versions, gemfile_parser.ruby_version)
          next [source, requirement] if newer.empty?

          limit = requirements_on(source, gems).find { |origin, _limit| origin.end_with?("the Gemfile") }&.last
          ["the entry of #{source} in the Gemfile", limit] if limit && newer.none? { |version| limit.satisfied_by?(version) }
        end.to_h
      end

      def limits_text(limits)
        return if limits.empty?

        listed = limits.first(MAX_LISTED_LIMITS).map { |source, requirement| "#{source} (#{requirement})" }
        listed << "#{limits.length - listed.length} more" if limits.length > listed.length
        "what requires an older version has to change too: #{listed.join(', ')}"
      end

      # What keeps Bundler from installing the new version of a gem.
      # "it also needs ransack >= 4.0, but the Gemfile requires ~> 2.6"
      def unmet_needs(gem_entry, version, gems, changing = [])
        obstacles_text(obstacles_to(gem_entry.name, version, gems, changing)).values.map { |text| "it also needs #{text}" }
      end

      # Maps the gems that stand in the way to a text. The shortest way to each of them is enough.
      def obstacles_text(obstacles)
        obstacles.group_by { |needs, _reason| needs.last.first }.transform_values do |ways|
          needs, reason = ways.min_by { |way, _reason| way.length }
          "#{needs.map { |need| need.join(' ') }.join(', which needs ')}, but #{reason}"
        end
      end

      # Maps what stands in the way, as in [["rails-html-sanitizer", "~> 1.6"], ["nokogiri", ">= 1.14"]], to the reason.
      def obstacles_to(name, version, gems, changing = [], depth: 0)
        changing |= [name]
        upgrade_index.needs_of(name, version).except(*changing).filter_map { |needed_name, needed| obstacle(needed_name, needed, gems, changing, depth) }.to_h
      end

      # Bundler updates what a new version needs on its own, but not if something else rules that out, and it takes no step back.
      def obstacle(name, needed, gems, changing, depth)
        locked = gemfile_parser.resolved_version(name)
        return if locked.nil? || needed.satisfied_by?(Gem::Version.new(locked))

        versions = upgrade_index.versions_meeting(name, needed)
        return if versions.empty?

        need = [name, needed.as_list.grep_v(/!=/).sort.reverse.join(", ")]
        others = lasting(requirements_on(name, gems).except(*changing), [name], versions, gems)
        # The way down is only a guess at the versions that Bundler takes, so only the Gemfile counts there.
        others = others.select { |source, _requirement| source.end_with?("the Gemfile") } if depth.positive?
        return [[need], others.first(MAX_LISTED_LIMITS).map { |source, requirement| "#{source} requires #{requirement}" }.join(" and ")] if others.any?
        return [[need], "#{locked} is locked, so limit #{name} in the Gemfile, too"] if versions.max < Gem::Version.new(locked)

        needs, reason = obstacle_below(name, versions.select { |item| item > Gem::Version.new(locked) }, gems, changing, depth)
        [[need, *needs], reason] if needs
      end

      # A version without an obstacle is enough.
      def obstacle_below(name, versions, gems, changing, depth)
        return if depth >= MAX_DEPTH_OF_NEEDS

        found = versions.reject(&:prerelease?).sort.reverse.lazy.map { |version| obstacles_to(name, version, gems, changing, depth: depth + 1).first }
        newest = found.first
        newest if newest && found.all?
      end

      def upgrade_index
        @upgrade_index ||= UpgradeLimits.new(http: http)
      end

      def exact_version(value)
        operator, version = Gem::Requirement.new(value.to_s).requirements.first
        version if operator == "="
      rescue Gem::Requirement::BadRequirementError
        nil
      end

      def resolved_version_for(gem_entry)
        gemfile_parser.resolved_version(gem_entry.name) || exact_version(gem_entry.version)
      end

      def build_result(gem_entry:, type:, severity:, detail:, cvss: nil, place: nil, **attributes)
        Result.new(
          gem_name: gem_entry.name,
          gemfile_line: gem_entry.line_number,
          gemfile_end_line: gem_entry.end_line,
          gemfile_path: gem_entry.gemfile_path,
          untaken_lines: gem_entry.untaken_lines,
          gemfile_group: gem_entry.gemfile_group,
          reasons: [Result::Reason.new(type: type, detail: detail, severity: severity, cvss: cvss, place: place)],
          severity: severity,
          **attributes
        )
      end

      def require_candidates(gem_entry)
        gem_entry.require_names.uniq
      end

      # Everything another gem may pass to +require+ to load this one, even when the Gemfile says require: false.
      def features_of(gem_entry)
        require_candidates(gem_entry) |
          gem_metadata_resolver.require_paths_for(gem_entry.name, version_requirement: metadata_version(gem_entry))
      end

      def metadata_version(gem_entry)
        (gemfile_parser.resolved_version(gem_entry.name) || gem_entry.version)&.to_s
      end

      def autoloaded_gem?(gem_entry)
        return true if AUTOLOADED_GEMS.include?(gem_entry.name)

        loaded_by_rails?(gem_entry.name, metadata_version(gem_entry))
      end

      # Many gems have a Railtie, but also work without Rails. Then nothing loads it.
      # Those that extend other code, such as scout_apm, may still do their work as soon as Bundler requires them.
      def loaded_by_rails?(gem_name, version)
        !TEMPLATE_GEMS.key?(gem_name) && !CALLED_GEMS.include?(gem_name) && gem_metadata_resolver.railtie?(gem_name, version_requirement: version) &&
          (rails_possible? || !gem_metadata_resolver.usage_blind_spot(gem_name, version_requirement: version).nil?)
      end

      # A lockfile that lacks entries of the Gemfile does not tell what they install.
      def rails_possible?
        locked = gemfile_parser.locked_versions
        locked.empty? || locked.key?("railties") || gemfile_parser.parse.any? { |gem_entry| !locked.key?(gem_entry.name) }
      end
    end
  end
end
