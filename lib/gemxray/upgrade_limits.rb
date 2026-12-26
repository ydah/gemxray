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

      releases = allowing_rails(name, releases)
      builds, sources = [platforms, ["ruby"]].map { |wanted| versions_for(releases, wanted, ruby || project_ruby) }
      builds.select { |candidate| candidate > current }.min || sources.select { |candidate| candidate >= current }.min || ((builds | sources).max if older)
    end

    # What Ruby that version of Rails needs, unless the project has it.
    def ruby_for_rails(project_ruby)
      target = Gem::Requirement.new(rails.count(".") == 1 ? "~> #{rails}.0" : rails)
      releases = releases_in_index("rails").select { |release| target.satisfied_by?(release.version) }
      text_of(releases.max_by(&:version).ruby) if releases.any? && releases.none? { |release| allowed?(release.ruby, ruby || project_ruby) }
    end

    def allows?(name, version, platforms)
      releases = allowing_rails(name, releases_in_index(name))
      [platforms, ["ruby"]].any? { |wanted| versions_for(releases, wanted, ruby).include?(version) }
    end

    # The lowest version that would do if the project had a newer Ruby, and what it requires.
    def version_for_newer_ruby(name, version, platforms, project_ruby)
      return if ruby

      releases = allowing_rails(name, releases_in_index(name)).select do |release|
        release.version > Gem::Version.new(version) && below?(release.ruby, project_ruby)
      end
      release = for_platforms(releases, platforms | ["ruby"]).min_by(&:version)
      [release.version, text_of(release.ruby)] if release
    end

    private

    attr_reader :http, :ruby, :rails

    # The builds of a version for single platforms often allow fewer versions of Ruby than its source.
    def ruby_requirement(name, version, platforms)
      blocking_requirement(for_platforms(releases_in_index(name).select { |release| release.version == Gem::Version.new(version) }, platforms), ruby)
    end

    # Bundler can compile the source for each platform. Without it, every platform needs a build that allows the version.
    def blocking_requirement(builds, target)
      return if builds.any? { |build| cpu_and_system(build.platform) == "ruby" && allowed?(build.ruby, target) }

      builds.map(&:ruby).find { |requirement| !allowed?(requirement, target) }
    end

    def versions_for(releases, platforms, target)
      for_platforms(releases, platforms).group_by(&:version).reject { |_version, builds| blocking_requirement(builds, target) }.keys
    end

    def allowing_rails(name, releases)
      releases.reject { |release| release.version.prerelease? || rules_out_rails?(name, release) }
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

    # "8.0" stands for all of its releases, and a requirement such as "= 8.0.1" allows one of them.
    def allowed?(requirement, target)
      targets = [target]
      if target.count(".") == 1
        named = requirement.requirements.map(&:last).reject(&:prerelease?).map(&:to_s).select { |version| version.start_with?("#{target}.") }
        targets += ["#{target}.999", *named, *named.map { |version| "#{version}.1" }]
      end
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
