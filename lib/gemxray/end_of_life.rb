# frozen_string_literal: true

require "date"
require "yaml"

module GemXray
  # Tells how long the release series of Ruby and Rails receive security fixes.
  class EndOfLife
    NOTICE_DAYS = 90
    Status = Struct.new(:series, :date, :over, :supported, keyword_init: true)

    def initialize(today: Date.today)
      @today = today
    end

    # nil as long as the series receives fixes for a while, or when it is newer than the data.
    def status_of(product, version)
      dates = data.fetch(product)
      series = version.to_s[/\A\d+\.\d+/]
      return if series.nil? || (!dates.key?(series) && !older_than_all?(series, dates.keys))

      date = dates[series]
      return if dates.key?(series) && !ends_soon?(date)

      supported = dates.reject { |_series, last_day| ends_soon?(last_day) }.keys.sort_by { |name| Gem::Version.new(name) }
      Status.new(series: series, date: date, over: date.nil? || date < @today, supported: supported)
    end

    private

    def ends_soon?(date)
      !date.nil? && date <= @today + NOTICE_DAYS
    end

    def older_than_all?(series, others)
      others.all? { |other| Gem::Version.new(series) < Gem::Version.new(other) }
    end

    def data
      @data ||= YAML.safe_load_file(File.join(GemXray.root, "data", "end_of_life.yml"), permitted_classes: [Date])
    end
  end
end
