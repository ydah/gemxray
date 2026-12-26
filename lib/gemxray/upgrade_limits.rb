# frozen_string_literal: true

module GemXray
  # Tells which locked gems rule out another version of Ruby or Rails, and which of their versions allow it.
  class UpgradeLimits
    # They have the same version as Rails, so they change together with it.
    RAILS_GEMS = %w[
      rails railties actioncable actionmailbox actionmailer actionpack actiontext actionview activejob activemodel activerecord activestorage activesupport
    ].freeze
    INDEX_LINE = /\A(?<version>[^\s-]+)(?:-(?<platform>\S+))? (?<dependencies>[^|]*)\|(?<conditions>.*)/.freeze

    # +dependencies+ maps names to requirements.
    Release = Struct.new(:version, :platform, :dependencies, :ruby)
    # What a gem requires, what that rules out, and whether that is too old for the gem.
    Limit = Struct.new(:requirement, :target, :too_old)

    def initialize(http:, ruby: nil, rails: nil)
      @http = http
      @ruby = ruby
      @rails = rails
    end

    # +dependencies+ and +platforms+ are those in the lockfile.
    def limits_of(name, version, dependencies, platforms, published:)
      limits = []
      requirement = ruby_requirement(name, version, platforms) if ruby && published
      limits << Limit.new("Ruby #{text_of(requirement)}", "Ruby #{ruby}", below?(requirement, ruby)) if requirement
      limit = dependencies.find { |dependency| limits_rails?(name, dependency.name, dependency.requirement) }
      limits << Limit.new("#{limit.name} #{text_of(limit.requirement)}", "Rails #{rails}", below?(limit.requirement, rails)) if limit
      limits
    end

    # The lowest version after the locked one that allows all of it, or the locked one if only its source does.
    # Many old versions name no upper limit, but do not work with a new Ruby or Rails either. So +older+ is for a step back.
    # Without the index of the gem, nothing is known about its versions.
    def allowing_version(name, version, platforms, project_ruby, older: false)
      current = Gem::Version.new(version)
      releases = releases_in_index(name)
      return :unknown if releases.empty?

      allowed = releases.select do |release|
        !release.version.prerelease? && allowed?(release.ruby, ruby || project_ruby) && !rules_out_rails?(name, release)
      end
      newer = allowed.select { |release| release.version > current }
      source = for_platforms(allowed, ["ruby"]).select { |release| release.version == current }
      [for_platforms(newer, platforms), source, newer].find(&:any?)&.map(&:version)&.min || (allowed.map(&:version).max if older)
    end

    private

    attr_reader :http, :ruby, :rails

    # The builds of a version for single platforms often allow fewer versions of Ruby than its source.
    def ruby_requirement(name, version, platforms)
      releases = for_platforms(releases_in_index(name).select { |release| release.version == Gem::Version.new(version) }, platforms)
      releases.first&.ruby if releases.none? { |release| allowed?(release.ruby, ruby) }
    end

    # "x86_64-linux" and "x86_64-linux-gnu" are the same.
    def for_platforms(releases, platforms)
      wanted = platforms.map { |platform| cpu_and_system(platform) }
      releases.select { |release| wanted.include?(cpu_and_system(release.platform)) }
    end

    def cpu_and_system(platform)
      platform.nil? || platform == "ruby" ? "ruby" : Gem::Platform.new(platform).to_a.first(2)
    end

    # The lower end first: ">= 3.0, < 3.4.dev"
    def text_of(requirement)
      requirement.as_list.sort.reverse.join(", ")
    end

    def rules_out_rails?(name, release)
      release.dependencies.any? { |dependency, requirement| limits_rails?(name, dependency, requirement) }
    end

    def limits_rails?(name, dependency, requirement)
      !rails.nil? && RAILS_GEMS.include?(dependency) && !RAILS_GEMS.include?(name) && !allowed?(requirement, rails)
    end

    def below?(requirement, target)
      requirement.requirements.any? { |operator, version| !operator.start_with?("<", "!") && Gem::Version.new(target) < version }
    end

    # "8.0" stands for all of its releases.
    def allowed?(requirement, target)
      targets = target.count(".") == 1 ? [target, "#{target}.999"] : [target]
      targets.any? { |version| requirement.satisfied_by?(Gem::Version.new(version)) }
    end

    def releases_in_index(name)
      response = http.get("#{DeprecatedGemFetcher::COMPACT_INDEX}#{name}")
      return [] unless response.success?

      response.body.each_line.filter_map { |line| release_from(line) }
    end

    # "1.0.0-java rack:< 4&>= 3,thor:>= 0|checksum:abc,ruby:>= 3.1"
    def release_from(line)
      match = line.match(INDEX_LINE)
      return unless match && Gem::Version.correct?(match[:version])

      dependencies, conditions = [match[:dependencies], match[:conditions]].map do |list|
        list.strip.split(",").to_h { |item| item.split(":", 2) }
      end
      Release.new(Gem::Version.new(match[:version]), match[:platform], dependencies.transform_values { |text| requirement(text) }, requirement(conditions["ruby"]))
    end

    def requirement(text)
      Gem::Requirement.new(text.to_s.empty? ? ">= 0" : text.split("&"))
    rescue Gem::Requirement::BadRequirementError
      Gem::Requirement.default
    end
  end
end
