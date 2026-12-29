# frozen_string_literal: true

require "pathname"
require "yaml"

module GemXray
  class Config
    DEFAULT_CONFIG_PATH = ".gemxray.yml"
    CONFIG_PATHS = [DEFAULT_CONFIG_PATH, ".gemxray.yaml"].freeze
    DEFAULTS = {
      gemfile_path: nil,
      format: "terminal",
      only: nil,
      except: [],
      ruby_version: nil,
      rails_version: nil,
      severity: "info",
      auto_fix: false,
      dry_run: false,
      ci: false,
      ci_fail_on: "warning",
      strict: false,
      comment: false,
      bundle_install: false,
      whitelist: [],
      scan_dirs: [],
      overrides: {},
      redundant_depth: 2,
      cache_ttl: 86_400,
      github: {
        base_branch: nil,
        labels: %w[dependencies cleanup],
        reviewers: [],
        per_gem: false,
        bundle_install: true
      },
      license: {
        enabled: true,
        allowed: [],
        deny_unknown: false,
        dependencies: false
      },
      archive: {
        enabled: true,
        github_token_env: "GITHUB_TOKEN",
        overrides: {}
      },
      security: {
        enabled: true,
        advisory_db_path: nil,
        danger_cvss: nil,
        ignore: []
      },
      deprecated: {
        enabled: true,
        check_readme: true
      },
      unmaintained: {
        enabled: true,
        threshold_days: 730,
        github_token_env: "GITHUB_TOKEN",
        overrides: {}
      }
    }.freeze
    OVERRIDE_KEYS = %i[severity ignore].freeze
    TEXTS = %i[gemfile_path base_branch advisory_db_path github_token_env].freeze
    SEVERITY_ORDER = { danger: 0, warning: 1, info: 2 }.freeze
    # Changes nothing until someone removes a "#". Active examples would hide findings, even vulnerabilities.
    TEMPLATE = <<~YAML.freeze
      # Settings of gemxray. Remove the "#" in front of the lines that you want to change.
      # All settings: https://ydah.github.io/gemxray/reference/configuration/
      version: 1

      # The lowest level that makes "scan --ci" fail: danger, warning, or info.
      #ci_fail_on: warning

      # Keep a gem that looks unused. "gemxray scan --format overrides" prints this for all current findings.
      #overrides:
      #  rqrcode:
      #    ignore: [unused]

      # More directories with code that uses your gems.
      #scan_dirs:
      #  - ../shared

      # Every gem with another license becomes a danger finding.
      #license:
      #  allowed: [MIT, Apache-2.0, BSD-2-Clause, BSD-3-Clause, ISC, Ruby]
      #  deny_unknown: false
      #  dependencies: false

      # Vulnerabilities that do not affect you.
      #security:
      #  danger_cvss: 7.0
      #  ignore:
      #    - CVE-2020-8161

      # Report gems without activity on GitHub for this long.
      #unmaintained:
      #  threshold_days: 730

      # Pull requests of "gemxray pr".
      #github:
      #  labels: [dependencies, cleanup]
      #  reviewers: []
      #  per_gem: false
      #  bundle_install: true
    YAML

    attr_reader :warnings, :config_path, :cache_ttl, :gemfile_path, :format, :only, :except, :ruby_version, :rails_version, :severity_threshold, :whitelist,
                :scan_dirs, :overrides, :redundant_depth, :github, :ci_fail_threshold,
                :license, :archive, :security, :deprecated, :unmaintained
    # With --since, the entries of the gems that the lockfile no longer has.
    attr_accessor :removed_gems

    def self.load(options = {})
      raw_options = symbolize_keys(options)
      explicit_path = raw_options.delete(:config_path)
      raise Error, "config file not found: #{explicit_path}" if explicit_path && !File.file?(explicit_path)

      config_path = explicit_path || default_config_path(raw_options[:gemfile_path] || default_gemfile)
      file_options = load_file_config(config_path)
      # Lists are merged, so an explicit --only has to replace the selection of the file.
      selection = raw_options.key?(:only) ? %i[only except] : []
      kept_options = file_options.reject { |key, _value| selection.include?(key) }
      merged = deep_merge(DEFAULTS, deep_merge(kept_options, raw_options))
      check_types(merged)

      new(merged, config_path: config_path, warnings: unknown_key_warnings(file_options, config_path))
    end

    # Settings next to the Gemfile count too, because they may protect gems from being removed.
    def self.default_config_path(gemfile_path)
      nearby = CONFIG_PATHS.map { |name| File.join(File.dirname(gemfile_path), name) }
      (CONFIG_PATHS + nearby).find { |path| File.file?(path) } || DEFAULT_CONFIG_PATH
    end

    # Looks in the directories above as well, but not outside the Git repository.
    def self.default_gemfile
      directories = Pathname.pwd.ascend.to_a
      top = directories.index { |directory| directory.join(".git").exist? } || 0
      directories.first(top + 1).product(%w[Gemfile gems.rb]).map { |directory, name| directory.join(name) }.find(&:file?)&.to_s || "Gemfile"
    end

    def self.load_file_config(path)
      raise Error, "#{path} is a link to a file that does not exist" if File.symlink?(path) && !File.exist?(path)
      return {} unless File.exist?(path)

      # In PowerShell, "gemxray scan --format overrides > .gemxray.yml" writes UTF-16.
      options = symbolize_keys(YAML.safe_load(File.read(path, mode: "rb:bom|utf-8").encode("utf-8", invalid: :replace), aliases: true) || {})
      raise Error, "#{path} must contain a mapping of settings" unless options.is_a?(Hash)

      options
    rescue Psych::Exception => e
      raise Error, "#{path} is not valid YAML: #{e.message.delete_prefix('(<unknown>): ')}"
    end

    # The defaults tell which settings are sections, numbers, or switches.
    def self.check_types(options, defaults = DEFAULTS, prefix = "")
      defaults.each do |key, default|
        expected = TEXTS.include?(key) ? expectation_for_text(options[key]) : expectation_for(default, options[key])
        raise Error, "#{prefix}#{key} must be #{expected}" if expected

        check_types(options[key], default, "#{prefix}#{key}.") if default.is_a?(Hash)
      end
    end

    # nil when the value fits.
    def self.expectation_for(default, value)
      case default
      when Hash
        "a mapping#{" with settings such as \"#{default.keys.first}\"" if default.any?}" unless value.is_a?(Hash)
      when Integer
        "a whole number, such as #{default}" unless value.to_s.match?(/\A\d+\z/)
      when true, false
        "true or false" unless %w[true false].include?(value.to_s)
      end
    end

    # A branch named 1.10 would silently become 1.1.
    def self.expectation_for_text(value)
      "text, in quotes if it looks like a number" if [Hash, Array, Numeric, true, false].any? { |kind| kind === value }
    end

    def self.unknown_key_warnings(options, path)
      nested = options.select { |key, value| DEFAULTS[key].is_a?(Hash) && DEFAULTS[key].any? && value.is_a?(Hash) }
      overrides = options[:overrides].is_a?(Hash) ? options[:overrides].select { |_gem_name, override| override.is_a?(Hash) } : {}
      sections = [
        ["", options, DEFAULTS.keys + [:version]],
        *nested.map { |key, value| ["#{key}.", value, DEFAULTS[key].keys] },
        *overrides.map { |gem_name, override| ["overrides.#{gem_name}.", override, OVERRIDE_KEYS] }
      ]
      sections.flat_map do |prefix, section, known|
        (section.keys - known).map { |key| "unknown setting in #{path}: #{prefix}#{key}#{GemXray.suggestion(key, known, prefix)}" }
      end
    end

    def self.symbolize_keys(value)
      case value
      when Hash
        value.each_with_object({}) do |(key, nested), result|
          # YAML reads "on" as true and "1" as a number.
          result[key.to_s.to_sym] = symbolize_keys(nested)
        end
      when Array
        value.map { |item| symbolize_keys(item) }
      else
        value
      end
    end

    def self.deep_merge(left, right)
      left.merge(right) { |_key, left_value, right_value| merge_values(left_value, right_value) }
    end

    def self.merge_values(left, right)
      case [left, right]
      in [Hash, Hash] then deep_merge(left, right)
      in [Array, Array] then (left + right).uniq
      in [_, nil] then left
      else right
      end
    end

    def initialize(options, config_path:, warnings: [])
      @config_path = config_path
      @warnings = warnings
      @gemfile_path = File.expand_path(options.fetch(:gemfile_path) || self.class.default_gemfile)
      @format = options.fetch(:format).to_s
      @only = normalize_analyzers(options[:only])
      @except = normalize_analyzers(options[:except]) || []
      @ruby_version = normalize_version(options[:ruby_version], "Ruby", "3.4")
      @rails_version = normalize_version(options[:rails_version], "Rails", "8.0")
      @severity_threshold = normalize_severity(options.fetch(:severity), "severity")
      @ci_fail_threshold = normalize_severity(options.fetch(:ci_fail_on), "ci_fail_on")
      @whitelist = Array(options[:whitelist]).map(&:to_s).uniq
      @scan_dirs = Array(options[:scan_dirs]).map(&:to_s).uniq
      @overrides = validate_overrides(options.fetch(:overrides))
      @redundant_depth = options.fetch(:redundant_depth).to_i
      @cache_ttl = options.fetch(:cache_ttl).to_i
      @github = options.fetch(:github)
      @license = options.fetch(:license)
      @archive = options.fetch(:archive)
      @security = validate_security(options.fetch(:security))
      @deprecated = options.fetch(:deprecated)
      @unmaintained = options.fetch(:unmaintained)
      @auto_fix = truthy?(options[:auto_fix])
      @dry_run = truthy?(options[:dry_run])
      @ci = truthy?(options[:ci])
      @strict = truthy?(options[:strict])
      @comment = truthy?(options[:comment])
      @bundle_install = truthy?(options[:bundle_install])
    end

    def lockfile_path
      GemfileParser.lockfile_path_for(gemfile_path)
    end

    def project_root
      @project_root ||= GemfileParser.project_root_for(gemfile_path)
    end

    def auto_fix?
      @auto_fix
    end

    def dry_run?
      @dry_run
    end

    def ci?
      @ci
    end

    def ci_failure?(results, warnings: [])
      return false unless ci?
      return true if @strict && warnings.any?

      Array(results).any? { |result| fails_ci?(result.severity) }
    end

    def fails_ci?(severity)
      severity_matches_threshold?(severity, ci_fail_threshold)
    end

    def comment?
      @comment
    end

    def bundle_install?
      @bundle_install
    end

    def whitelisted?(gem_name)
      whitelist.include?(gem_name.to_s)
    end

    def override_for(gem_name)
      overrides[gem_name.to_sym] || overrides[gem_name.to_s]
    end

    def ignore_gem?(gem_name)
      override = override_for(gem_name)
      override && override[:severity].to_s == "ignore"
    end

    def override_severity_for(gem_name)
      override = override_for(gem_name)
      severity = override && override[:severity]
      return nil if severity.nil? || severity.to_s == "ignore"

      normalize_severity(severity, "overrides.#{gem_name}.severity", "ignore")
    end

    # Settings for other gems that are not installed are fine: "missing" reports such gems, and projects can share a file.
    def misspelled_gem_warnings(gem_names)
      return [] unless defined?(DidYouMean)

      configured = [*whitelist, *overrides.keys.map(&:to_s)].uniq
      others = (gem_names - configured).to_h { |name| [name, name.downcase.tr("_", "-")] }
      # Many gems have similar names, such as activemodel and activerecord, or rack and racc.
      (configured - gem_names).select { |name| name.length > 4 }.filter_map do |name|
        similar, = others.find { |_name, other| DidYouMean::Levenshtein.distance(name.downcase.tr("_", "-"), other) <= 1 }
        "the settings name a gem that is not installed: #{name} (did you mean #{similar}?)" if similar
      end
    end

    # A copy that also leaves out the findings of the given analyzers: { "puma" => [:unused] }
    def ignoring(analyzers)
      dup.tap do |config|
        config.overrides = analyzers.reduce(overrides) do |all, (gem_name, ignored)|
          all.merge(gem_name.to_sym => { **(override_for(gem_name) || {}), ignore: ignored_analyzers(gem_name) | ignored })
        end
      end
    end

    # The same settings for another copy of the project.
    def in_directory(directory)
      dup.tap do |config|
        config.gemfile_path = File.join(directory, gemfile_path.delete_prefix("#{project_root}/"))
        config.scan_dirs = scan_dirs.map { |path| Pathname(File.expand_path(path, project_root)).relative_path_from(Pathname(project_root)).to_s }
        config.project_root = directory
      end
    end

    # Analyzers whose findings are left out for this gem, while the others still apply.
    def ignored_analyzers(gem_name)
      normalize_analyzers(override_for(gem_name)&.fetch(:ignore, nil)) || []
    end

    def severity_in_scope?(severity)
      severity_matches_threshold?(severity, severity_threshold)
    end

    # nil means the default branch of the remote.
    def github_base_branch
      github.fetch(:base_branch, nil)
    end

    def github_labels
      Array(github.fetch(:labels, [])).map(&:to_s)
    end

    def github_reviewers
      Array(github.fetch(:reviewers, [])).map(&:to_s)
    end

    def github_per_gem?
      truthy?(github.fetch(:per_gem, false))
    end

    def github_bundle_install?
      truthy?(github.fetch(:bundle_install, true))
    end

    def license_enabled?
      truthy?(license.fetch(:enabled, false))
    end

    def license_allowed
      Array(license.fetch(:allowed, [])).map(&:to_s)
    end

    def license_dependencies?
      truthy?(license.fetch(:dependencies, false))
    end

    def license_deny_unknown?
      truthy?(license.fetch(:deny_unknown, false))
    end

    def archive_enabled?
      truthy?(archive.fetch(:enabled, false))
    end

    def archive_github_token
      github_token(archive)
    end

    def security_enabled?
      truthy?(security.fetch(:enabled, false))
    end

    def security_advisory_db_path
      path = security.fetch(:advisory_db_path, nil).to_s
      File.expand_path(path, project_root) unless path.empty?
    end

    # Lower scores are only a warning. Without a setting, every vulnerability is a danger.
    def security_danger_cvss
      security.fetch(:danger_cvss, nil) || 0
    end

    def security_ignored_advisories
      Array(security.fetch(:ignore, [])).map { |identifier| identifier.to_s.upcase }
    end

    def deprecated_enabled?
      truthy?(deprecated.fetch(:enabled, false))
    end

    def deprecated_check_readme?
      truthy?(deprecated.fetch(:check_readme, true))
    end

    def unmaintained_enabled?
      truthy?(unmaintained.fetch(:enabled, false))
    end

    def unmaintained_threshold_days
      unmaintained.fetch(:threshold_days, 730).to_i
    end

    def unmaintained_github_token
      github_token(unmaintained)
    end

    def unmaintained_overrides
      unmaintained.fetch(:overrides, {})
    end

    protected

    attr_writer :overrides, :gemfile_path, :project_root, :scan_dirs

    private

    def validate_overrides(overrides)
      overrides.each do |gem_name, override|
        next if override.is_a?(Hash)

        raise Error, "overrides.#{gem_name} must be a mapping such as { severity: ignore }"
      end
    end

    def validate_security(security)
      score = security[:danger_cvss]
      return security if score.nil? || (score.is_a?(Numeric) && score.between?(0, 10))

      raise Error, "security.danger_cvss must be a number from 0 to 10, such as 7.0"
    end

    def github_token(section)
      name = section.fetch(:github_token_env, "GITHUB_TOKEN")
      names = name == "GITHUB_TOKEN" ? [name, "GH_TOKEN"] : [name]
      ENV.values_at(*names).find { |token| !token.to_s.empty? }
    end

    def normalize_version(value, name, example)
      return if value.nil?

      value.to_s[/\A\d+\.\d+(?:\.\d+)?\z/] || raise(Error, "invalid #{name} version: #{value} (expected something like #{example})")
    end

    def normalize_analyzers(value)
      items =
        case value
        when nil then nil
        when String then value.split(",")
        else Array(value)
        end

      items&.map { |item| item.to_s.strip }&.reject(&:empty?)&.map(&:to_sym)
    end

    def normalize_severity(value, setting, *others)
      key = value.to_s.strip.downcase.to_sym
      return key if SEVERITY_ORDER.key?(key)

      raise Error, "unknown value for #{setting}: #{value} (available: #{[*SEVERITY_ORDER.keys.reverse, *others].join(', ')})"
    end

    def truthy?(value)
      value == true || value.to_s == "true"
    end

    def severity_matches_threshold?(severity, threshold)
      SEVERITY_ORDER.fetch(severity) <= SEVERITY_ORDER.fetch(threshold)
    end
  end
end
