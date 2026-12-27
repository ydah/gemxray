# frozen_string_literal: true

require "yaml"

module GemXray
  class StdgemsClient
    def initialize(data_path: File.join(GemXray.root, "data", "ruby_gems.yml"))
      @data_path = data_path
    end

    def default_gems_for(version)
      gems_for("default", version) + gems_for("core", version)
    end

    def bundled_gems_for(version)
      gems_for("bundled", version)
    end

    def dropped_gems_for(version)
      gems_for("dropped", version)
    end

    # Default gems turn into bundled gems or disappear over time, and from then on the Gemfile has to list them.
    def lasting_default_gems_for(version)
      default_gems_for(version) - data.fetch_values("bundled", "dropped").flat_map(&:values).flatten
    end

    # Gems that ship with some Ruby and that other gems therefore require without declaring them.
    def bundled_gem?(gem_name)
      gem_name == "webrick" || data.fetch("bundled").values.flatten.include?(gem_name)
    end

    private

    # A Ruby that is newer than the data is treated like the latest known one.
    def gems_for(kind, version)
      requested = Gem::Version.new(version.to_s[/\d+\.\d+/] || RUBY_VERSION[/\d+\.\d+/])
      lists = data.fetch(kind)
      known = lists.keys.select { |key| Gem::Version.new(key) <= requested }
      known.empty? ? [] : lists.fetch(known.max_by { |key| Gem::Version.new(key) })
    end

    def data
      @data ||= YAML.safe_load(File.read(@data_path))
    end
  end
end
