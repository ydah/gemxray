# frozen_string_literal: true

module GemXray
  class Result
    SEVERITIES = { danger: 0, warning: 1, info: 2 }.freeze
    # Only these reasons mean the project works without the entry; every other finding concerns a gem still in use.
    CLEANUP_REASON_TYPES = %i[unused redundant version_redundant].freeze

    # "Review chronic and consider a maintained alternative"
    GENERAL_ADVICE_PATTERN = /\balternative\b/.freeze

    # +place+ is the Location of the code that the finding is about, if there is one.
    Reason = Struct.new(:type, :detail, :severity, :cvss, :place, keyword_init: true) do
      def advisories
        detail.scan(/\b(?:CVE|GHSA|OSVDB)-[\w-]+/)
      end

      # Whether it tells which gem brings this one in, instead of a problem.
      def path?
        detail.start_with?("installed through ")
      end

      def initialize(detail:, **others)
        super(detail: GemXray.plain(detail), **others)
      end

      def to_h
        { type: type.to_s, detail: detail, cvss: cvss, path: place&.path, line: place&.line }.compact
      end
    end

    # An entry in the Gemfile or in a file that it evaluates, or a line of the code. A gem can be declared more than once.
    Location = Struct.new(:path, :line, :end_line) do
      def to_s
        "#{GemXray.display_path(path || 'Gemfile')}:#{line}"
      end
    end

    # Drops results from a selection whose gem would disappear together with the selected gem that still brings it in.
    def self.removable_together(results)
      selected = results.to_h { |result| [result.gem_name, result] }
      results.reject { |result| result.only_redundant? && !installed_after_removal?(result.provided_by, selected) }
    end

    def self.installed_after_removal?(gem_name, selected, visited = [])
      result = selected[gem_name]
      return true unless result
      return false if result.provided_by.nil? || visited.include?(gem_name)

      installed_after_removal?(result.provided_by, selected, visited + [gem_name])
    end
    private_class_method :installed_after_removal?

    # +provided_by+ names the Gemfile entry that installs a redundant gem as its dependency.
    attr_reader :gem_name, :locations, :gemfile_group, :reasons, :provided_by
    attr_accessor :severity

    def initialize(gem_name:, gemfile_line: nil, gemfile_end_line: nil, gemfile_path: nil, untaken_lines: [], gemfile_group: nil, suggestion: nil,
                   reasons: [], severity: nil, provided_by: nil)
      @gem_name = gem_name
      @locations = gemfile_line ? [Location.new(gemfile_path, gemfile_line, gemfile_end_line || gemfile_line)] : []
      @locations += untaken_lines.map { |line, end_line| Location.new(gemfile_path, line, end_line) }
      @gemfile_group = gemfile_group
      @hints = [suggestion && GemXray.plain(suggestion)].compact
      @reasons = reasons.dup
      @provided_by = provided_by
      @severity = severity || infer_severity
    end

    def add_reason(type:, detail:, severity:, cvss: nil, place: nil)
      reasons << Reason.new(type: type.to_sym, detail: detail, severity: severity.to_sym, cvss: cvss, place: place)
      self.severity = infer_severity
      self
    end

    def merge!(other)
      # GitHub cuts long annotations, so what matters most comes first.
      @hints = SEVERITIES.fetch(other.severity) < SEVERITIES.fetch(severity) ? other.hints | hints : hints | other.hints
      # A gem can be in the Gemfile more than once.
      (other.reasons - reasons).each do |reason|
        add_reason(type: reason.type, detail: reason.detail, severity: reason.severity, cvss: reason.cvss, place: reason.place)
      end
      @reasons = reasons.sort_by.with_index { |reason, index| [SEVERITIES.fetch(reason.severity), index] }
      @locations |= other.locations
      self.gemfile_group ||= other.gemfile_group
      self.provided_by ||= other.provided_by
      self
    end

    # "bundle update --conservative rack" becomes "bundle update --gemfile api/Gemfile --conservative rack".
    def add_to_commands(option)
      @hints = hints.map { |hint| hint.gsub(/\bbundle (?:update(?= --(?:conservative|bundler)\b)|lock(?= --add-platform)|install\b)/) { |command| "#{command}#{option}" } }
    end

    # What the analyzers suggest for this very gem. Nobody needs an alternative to an unused gem, or two hints to look for one.
    def advice
      general, specific = hints.partition { |hint| hint.match?(GENERAL_ADVICE_PATTERN) }
      settled = specific.any? { |hint| hint.match?(/\AReplace \S+ with /) } || reasons.any? { |reason| reason.type == :unused && reason.severity == :danger }
      texts = specific + general.first(settled ? 0 : 1)
      texts.join("; ") if texts.any?
    end

    def suggestion
      return advice if advice
      return "Review this entry in Gemfile" if cleanup_reasons.empty?
      return "Keep this entry in Gemfile if it is intentional" if cleanup_reasons.all? { |reason| reason.severity == :info }
      return "Remove this entry from Gemfile if you find no use of the gem" if reasons.any? { |reason| reason.type == :unused && reason.severity != :danger }

      "Consider removing this entry from Gemfile"
    end

    def gemfile_path
      locations.first&.path
    end

    def gemfile_line
      locations.first&.line
    end

    def gemfile_end_line
      locations.first&.end_line
    end

    # The most severe vulnerabilities come first, because GitHub shows only the first ten annotations.
    def sort_key
      [SEVERITIES.fetch(severity), -(reasons.filter_map(&:cvss).max || 0), gem_name]
    end

    def reason_types
      reasons.map(&:type).uniq
    end

    # Findings of several types repeat how the gem got into the bundle.
    def details
      reasons.map(&:detail).uniq
    end

    def type_label
      reason_types.map { |type| type.to_s.tr("_", "-") }.join(" + ")
    end

    def danger?
      severity == :danger
    end

    def info?
      severity == :info
    end

    def cleanup_candidate?
      return false if locations.empty?

      cleanup_reasons.any?
    end

    def only_redundant?
      cleanup_reasons.any? && cleanup_reasons.all? { |reason| reason.type == :redundant }
    end

    def auto_removable?
      cleanup_candidate? && danger? && cleanup_reasons.any? { |reason| reason.severity == :danger }
    end

    def to_h
      {
        gem_name: gem_name,
        severity: severity.to_s,
        reasons: reasons.map(&:to_h),
        gemfile_path: gemfile_path,
        gemfile_line: gemfile_line,
        gemfile_locations: locations.map { |location| { path: location.path, line: location.line, end_line: location.end_line } },
        gemfile_group: gemfile_group,
        suggestion: suggestion
      }
    end

    protected

    attr_reader :hints
    attr_writer :gemfile_group, :provided_by

    private

    def cleanup_reasons
      reasons.select { |reason| CLEANUP_REASON_TYPES.include?(reason.type) }
    end

    def infer_severity
      severities = reasons.map(&:severity)
      severities.min_by { |value| SEVERITIES.fetch(value) } || :info
    end
  end
end
