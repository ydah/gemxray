# frozen_string_literal: true

module GemXray
  # Tells which locked gems rule out another version of Ruby or Rails, and which of their versions allow it.
  class UpgradeLimits
    # They have the same version as Rails, so they change together with it.
    RAILS_GEMS = %w[
      rails railties actioncable actionmailbox actionmailer actionpack actiontext actionview activejob activemodel activerecord activestorage activesupport
    ].freeze
    # Since Ruby 3.1, RubyInstaller builds for the second one.
    WINDOWS = %w[x64-mingw32 x64-mingw-ucrt].freeze
    INDEX_LINE = /\A(?<version>[^\s-]+)(?:-(?<platform>\S+))? (?<dependencies>[^|]*)\|(?<conditions>.*)/.freeze

    # +dependencies+ maps names to requirements.
    Release = Struct.new(:version, :platform, :dependencies, :ruby)
    # What a gem requires, what that rules out, and whether that is too old for the gem.
    Limit = Struct.new(:requirement, :target, :too_old)
    # +kind+ is :update, :source, :newest_source, :windows, :older, :newer_ruby, :none, or :unknown.
    Fix = Struct.new(:kind, :version, :needed_ruby)

    # +rails_gems+ are the gems of Rails that the project uses.
    def initialize(http:, ruby: nil, rails: nil, rails_gems: [])
      @http = http
      @ruby = ruby
      @rails = rails
      @rails_gems = rails_gems
      @releases = {}
      @requirements = {}
    end

    # +dependencies+ and +platforms+ are those in the lockfile.
    def limits_of(name, version, dependencies, platforms, published:, ruby_override: nil)
      [(limit_on_ruby(name, version, platforms, ruby_override) if ruby && published), limit_on_rails(name, dependencies)].compact
    end

    # What to do about a locked version that does not allow all of it.
    # Many old versions name no upper limit, but do not work with a new Ruby or Rails either. So +older+ is for a step back.
    def fix_for(name, version, platforms, project_ruby, older: false)
      current = Gem::Version.new(version)
      index = releases_in_index(name)
      return Fix.new(:unknown) if index.empty?

      releases = allowing_rails(name, index)
      builds, sources = [platforms, ["ruby"]].map { |wanted| versions_for(releases, wanted, ruby || project_ruby) }
      update = builds.select { |candidate| candidate > current }.min
      return Fix.new(:update, update) if update

      windows = versions_for_windows(releases, platforms, ruby || project_ruby).select { |candidate| candidate >= current }.min
      return Fix.new(:windows, windows) if windows

      fix_with_source(sources.select { |candidate| candidate >= current }, index) ||
        (Fix.new(:older, (builds | sources).max) if older && (builds | sources).any?) ||
        fix_with_newer_ruby(releases.select { |release| release.version > current }, platforms, project_ruby) || Fix.new(:none)
    end

    # What Ruby that version of Rails needs, unless the project has it.
    def ruby_for_rails(project_ruby)
      releases = rails_releases
      text_of(releases.max_by(&:version).ruby) if releases.any? && releases.none? { |release| allowed?(release.ruby, ruby || project_ruby) }
    end

    # The newest version that the user can mean, such as 8.0.4 for "8.0".
    def newest_rails
      rails_releases.map(&:version).max
    end

    def unknown_rails?
      rails_releases.empty? && releases_in_index("rails").any?
    end

    def allows?(name, version, platforms)
      releases = allowing_rails(name, releases_in_index(name))
      [platforms, ["ruby"]].any? { |wanted| versions_for(releases, wanted, ruby).include?(version) }
    end

    # The dependencies of that version.
    def needs_of(name, version)
      release = releases_in_index(name).select { |candidate| candidate.version == version }.min_by { |candidate| candidate.platform.to_s }
      release ? release.dependencies : {}
    end

    # Newer versions that allow one of these versions of each of the names, or no longer need them.
    def versions_allowing(name, after, names, versions, project_ruby)
      releases_in_index(name).select do |release|
        release.version > after && !release.version.prerelease? && allowed?(release.ruby, project_ruby) &&
          release.dependencies.slice(*names).values.all? { |requirement| versions.any? { |version| requirement.satisfied_by?(version) } }
      end.map(&:version)
    end

    # Newer versions that declare that dependency.
    def versions_needing(name, after, dependency)
      releases_in_index(name).select { |release| release.version > after && !release.version.prerelease? && release.dependencies.key?(dependency) }.map(&:version)
    end

    def versions_meeting(name, requirement)
      releases_in_index(name).map(&:version).select { |version| requirement.satisfied_by?(version) }
    end

    private

    attr_reader :http, :ruby, :rails, :rails_gems

    def limit_on_ruby(name, version, platforms, override)
      requirement = ruby_requirement(name, version, platforms)
      requirement = override.apply_to(requirement) if requirement && override
      Limit.new("Ruby #{text_of(requirement)}", "Ruby #{ruby}", below?(requirement, ruby)) unless requirement.nil? || allowed?(requirement, ruby)
    end

    def limit_on_rails(name, dependencies)
      limit = dependencies.find { |dependency| limits_rails?(name, dependency.name, dependency.requirement) }
      too_old = !limit.nil? && below?(limit.requirement, rails)
      limit ||= dependencies.find { |dependency| rules_out_need_of_rails?(dependency.name, dependency.requirement) } unless RAILS_GEMS.include?(name)
      Limit.new("#{limit.name} #{text_of(limit.requirement)}", "Rails #{rails}", too_old) if limit
    end

    def versions_for_windows(releases, platforms, target)
      return [] unless platforms.include?(WINDOWS.first) && Gem::Version.new(target) >= Gem::Version.new("3.1")

      versions_for(releases, platforms - [WINDOWS.first] | [WINDOWS.last], target)
    end

    # An old source often does not compile with a new Ruby. Without builds of the newest version, there is nothing to wait for.
    def fix_with_source(versions, index)
      return if versions.empty?

      builds = index.any? { |release| release.version == versions.max && cpu_and_system(release.platform) != "ruby" }
      Fix.new(builds ? :source : :newest_source, versions.max)
    end

    # The lowest version that would do if the project had a newer Ruby.
    def fix_with_newer_ruby(newer, platforms, project_ruby)
      release = for_platforms(newer.select { |candidate| below?(candidate.ruby, ruby || project_ruby) }, platforms | ["ruby"]).min_by(&:version)
      Fix.new(:newer_ruby, release.version, text_of(release.ruby)) if release
    end

    def rails_releases
      target = Gem::Requirement.new(rails.count(".") == 1 ? "~> #{rails}.0" : rails)
      releases_in_index("rails").select { |release| target.satisfied_by?(release.version.release) }
    end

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

    # jquery-rails 4.0.1 allows railties 8.0, but not the version of rails-dom-testing that actionpack 8.0 requires.
    def rules_out_need_of_rails?(dependency, requirement)
      return false unless needs_of_rails.key?(dependency)

      versions = releases_in_index(dependency).map(&:version)
      versions.any? && versions.none? { |version| [requirement, *needs_of_rails[dependency]].all? { |needed| needed.satisfied_by?(version) } }
    end

    # The requirements of the newest version that the user can mean: { "rack" => [">= 2.2.4", ">= 3.0"] }
    def needs_of_rails
      @needs_of_rails ||= begin
        version = newest_rails if rails
        needs = version ? rails_gems.flat_map { |name| needs_of(name, version).to_a } : []
        needs.group_by(&:first).except(*RAILS_GEMS).transform_values { |pairs| pairs.map(&:last) }
      end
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
      release.dependencies.any? do |dependency, requirement|
        limits_rails?(name, dependency, requirement) || (!RAILS_GEMS.include?(name) && rules_out_need_of_rails?(dependency, requirement))
      end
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
      @releases[name] ||= read_index(name)
    end

    def read_index(name)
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

    # An index repeats the same few requirements for hundreds of versions.
    def requirement(text)
      @requirements[text] ||= Gem::Requirement.new(text.to_s.empty? ? ">= 0" : text.split("&"))
    rescue Gem::Requirement::BadRequirementError
      Gem::Requirement.default
    end
  end
end
