# frozen_string_literal: true

module GemXray
  module Analyzers
    class UnusedAnalyzer < Base
      include LoadedLibraries

      KNOWN_DEV_TOOLS = %w[
        annotate annotaterb better_errors binding_of_caller brakeman bundler-audit byebug codecov
        database_consistency debug derailed_benchmarks erb_lint factory_bot factory_bot_rails faker fasterer foreman gemxray haml_lint
        i18n-tasks irb kamal lefthook listen overcommit parallel_tests racc rake rbs reek rspec rspec-core rspec-rails
        flamegraph rb-fsevent rb-inotify rb-kqueue rbtrace memory_profiler ruby-lsp ruby-prof rubycritic slim_lint solargraph sorbet stackprof steep tapioca yard
      ].freeze
      # Plugins of these tools are loaded by the tool itself.
      DEV_TOOL_FAMILIES = /\A(?:capistrano|danger|guard|pronto|pry|rubocop|ruby-lsp|simplecov|spring|standard)(?:[-_]|\z)/.freeze

      # Production has a use for these as well: tasks, consoles, sample data, deployment, and profiling.
      DEPLOYED_TOOLS = /\A(?:(?:capistrano|pry)(?:[-_].*)?|faker|flamegraph|foreman|irb|kamal|listen|memory_profiler|racc|rake|rbs|rbtrace|ruby-prof|stackprof)\z/.freeze

      # Gems that these libraries load by themselves, without depending on them.
      OPTIONAL_BACKENDS = {
        "activerecord" => %w[mysql2 pg sqlite3 trilogy],
        "capybara" => %w[launchy],
        "execjs" => %w[duktape mini_racer therubyracer therubyrhino],
        "geocoder" => %w[geoip hive_geoip2 ip2location_ruby maxminddb],
        "httpi" => %w[curb em-http-request em-synchrony excon http httpclient net-http-persistent],
        "i18n-tasks" => %w[deepl-rb ruby-openai],
        "kramdown" => %w[kramdown-parser-gfm],
        "multi_json" => %w[fast_jsonparser oj yajl-ruby],
        "multi_xml" => %w[libxml-ruby nokogiri oga ox],
        "net-ssh" => %w[bcrypt_pbkdf ed25519 x25519],
        "notiffany" => %w[growl libnotify rb-notifu ruby_gntp terminal-notifier-guard],
        "octokit" => %w[faraday-retry],
        "rack" => %w[falcon puma thin webrick],
        "redis-client" => %w[hiredis-client],
        "sequel" => %w[mysql2 pg sqlite3 tiny_tds trilogy],
        "sprockets" => %w[
          babel-transpiler closure-compiler coffee-script eco ejs jsminc sass sassc uglifier yui-compressor zopfli
        ],
        "ssh_data" => %w[ed25519],
        "tilt" => %w[
          RedCloth asciidoctor babel-transpiler builder coffee-script commonmarker csv erubi haml herb kramdown liquid
          livescript markaby nokogiri org-ruby pandoc-ruby prawn radius rdiscount rdoc redcarpet sass sass-embedded sassc slim
          typescript-node yajl-ruby
        ],
        "yard" => %w[RedCloth asciidoctor bluecloth commonmarker kramdown maruku org-ruby rdiscount redcarpet rpeg-markdown]
      }.freeze

      # These look for many libraries to record what they do, which does not make the libraries necessary.
      MONITORING_GEMS = /\A(?:airbrake|appsignal|bugsnag|datadog|ddtrace|elastic-apm|honeybadger|instana|newrelic|opentelemetry|rollbar|
                             scout_apm|sentry|skylight)(?:[-_]|\z)/x.freeze

      UNREAD_DIRECTORIES = (CodeScanner::PRUNED_DIRECTORIES + CodeScanner::PRUNED_ROOT_DIRECTORIES).freeze

      # Jekyll and Nanoc load the gems in these groups on their own.
      PLUGIN_GROUPS = %i[jekyll_plugins nanoc].freeze

      def initialize(**)
        super
        @needs_lock = Mutex.new
        @needs = {}
        @asset_references = AssetReferences.new(config)
      end

      def analyze(gems)
        unused = unused_in_gemfile(gems)
        unused + only_for_development(gems, unused) + unused_in_gemspecs(gems)
      end

      protected

      def unused_in_gemfile(gems)
        unused = concurrent_filter_map(gems) do |gem_entry|
          gem_entry unless skipped?(gem_entry) || known_dev_tool?(gem_entry.name) || gem_used?(gem_entry, gems)
        end
        kept = dependency_resolver ? dependency_resolver.installed_by((gems - unused).map(&:name)) : []

        concurrent_filter_map(unused) do |gem_entry|
          path = dependency_resolver&.find_parent(target: gem_entry.name, roots: gems.map(&:name), max_depth: Float::INFINITY)
          next if undeclared_loader(gem_entry, gems)

          adjustment = adjusted_dependency(gem_entry, path[:gems][-2]) if path
          blind_spot = adjustment || needed_dependency(gem_entry, kept) || usage_blind_spot(gem_entry, gems, installed_anyway: !path.nil?)
          # Closer gems are the subject of the analyzer for redundant entries.
          installer = path[:gems][-2] if path && blind_spot.nil? && path[:edges].length > config.redundant_depth

          build_result(
            gem_entry: gem_entry,
            type: :unused,
            severity: severity_of(gem_entry, adjustment, blind_spot),
            detail: "#{detail_for(gem_entry, blind_spot)}#{"; #{installer} installs it, too" if installer}"
          )
        end
      end

      # A binstub or a file of settings mentions the tool, but only a Rakefile or other code needs it in production.
      def idle_tool?(gem_entry)
        return false if !known_dev_tool?(gem_entry.name) || gem_entry.name.match?(DEPLOYED_TOOLS) || skipped?(gem_entry)

        constants = gem_metadata_resolver.constant_candidates_for(gem_entry.name, version_requirement: metadata_version(gem_entry))
        !code_snapshot.require_used?(require_candidates(gem_entry)) && !code_snapshot.constant_used?(constants)
      end

      def unused_dependency(gem_entry, kept, declared, gems, only_in_tests:)
        # It may limit the version of what another dependency installs.
        return if kept.include?(gem_entry.name)

        blind_spot = needed_dependency(gem_entry, kept) ||
                     ("Rails applications may load it on their own" if autoloaded_gem?(gem_entry)) ||
                     usage_blind_spot(gem_entry, gems + declared - [gem_entry], installed_anyway: false)
        gemspec = File.basename(gem_entry.gemfile_path)
        detail = only_in_tests ? with_doubt("only the tests use it", blind_spot) : detail_for(gem_entry, blind_spot)
        change = only_in_tests ? "making it a development dependency in" : "removing the dependency from"
        build_result(
          gem_entry: gem_entry, type: :unused_dependency, severity: blind_spot ? :info : :warning,
          detail: "#{gemspec} declares it, but #{detail}",
          suggestion: "Consider #{change} #{gemspec}, so that those who install your gem do not get it"
        )
      end

      # Bundler loads entries of the Gemfile, but not the dependencies of a gemspec, so only this counts for them.
      def used_by_code?(gem_entry, gems)
        used_directly?(gem_entry) || uses_assets?(gem_entry) || used_through_component?(gem_entry.name, gems)
      end

      private

      attr_reader :asset_references

      # What production installs, although only the tests or the developers need it.
      def only_for_development(gems, unused)
        outside_tests = code_snapshot.outside_tests if deployed?
        return [] unless outside_tests

        deployed = gems.select { |gem_entry| gem_entry.groups.empty? || gem_entry.groups.intersect?(%i[default production]) }
        without_tests = with_code(outside_tests)
        found = without_tests.unused_in_gemfile(deployed).to_h { |result| [result.gem_name, result] }.except(*unused.map(&:gem_name))
        deployed.reject { |gem_entry| installed_by_others?(gem_entry, deployed) }.filter_map do |gem_entry|
          if found.key?(gem_entry.name)
            doubt = found[gem_entry.name].reasons.first.detail[/; verify manually .*/]
            misplaced(gem_entry, "only the tests use it, but production installs it as well#{doubt}", "group test")
          elsif without_tests.idle_tool?(gem_entry)
            misplaced(gem_entry, "it is a tool for development, but production installs it as well", "groups development and test")
          end
        end
      end

      def misplaced(gem_entry, detail, groups)
        build_result(gem_entry: gem_entry, type: :development_only, severity: :info, detail: detail, suggestion: "Consider moving this entry to the #{groups}")
      end

      # Keeps what is known about the gems and the asset references, because finding it out takes a while.
      def with_code(snapshot)
        dup.tap { |copy| copy.instance_variable_set(:@code_snapshot, snapshot) }
      end

      # A Rails engine has a directory "app" as well, but its Gemfile is only for its developers.
      def deployed?
        %w[app config.ru].any? { |name| File.exist?(File.join(config.project_root, name)) } && Dir.glob("*.gemspec", base: config.project_root).empty?
      end

      def installed_by_others?(gem_entry, gems)
        dependency_resolver&.installed_by(gems.map(&:name) - [gem_entry.name])&.include?(gem_entry.name)
      end

      # Everyone who installs the gem of this project gets these as well.
      def unused_in_gemspecs(gems)
        gemfile_parser.runtime_dependencies.group_by(&:gemfile_path).flat_map do |path, declared|
          next [] if only_bundles_others?(File.dirname(path))

          # What only the tests use belongs to the development dependencies.
          without_tests = with_code(code_snapshot.outside_tests || code_snapshot)
          unused = concurrent_filter_map(declared) do |gem_entry|
            next if gems.any? { |other| other.name == gem_entry.name } || skipped?(gem_entry) || known_dev_tool?(gem_entry.name)

            gem_entry unless without_tests.used_by_code?(gem_entry, gems)
          end
          kept = dependency_resolver ? dependency_resolver.installed_by((declared - unused).map(&:name)) : []
          concurrent_filter_map(unused) { |gem_entry| without_tests.unused_dependency(gem_entry, kept, declared, gems, only_in_tests: used_by_code?(gem_entry, gems)) }
        end
      end

      # Like the gem "rails", which has no code of its own.
      def only_bundles_others?(directory)
        Dir.glob("{app,exe,lib}/**/*", base: directory).none? do |file|
          path = File.join(directory, file)
          File.file?(path) && File.basename(file) != "version.rb" && File.read(path, encoding: "utf-8").scrub.match?(/^\s*def\b/)
        end
      end

      # Like for redundant gems, a version or source for a dependency of another gem is probably there on purpose.
      def severity_of(gem_entry, adjustment, blind_spot)
        return :info if adjustment

        gem_entry.development_group? || blind_spot ? :warning : :danger
      end

      # Without twilio-ruby, for example, code that uses Faraday fails if no other gem installs it.
      def needed_dependency(gem_entry, kept)
        return unless dependency_resolver

        lost = dependency_resolver.installed_by([gem_entry.name]) - kept - [gem_entry.name] - default_gems
        name = lost.find do |dependency|
          code_snapshot.require_used?([dependency, dependency.tr("-", "/")]) ||
            used_through_package?(dependency, gemfile_parser.resolved_version(dependency)&.to_s)
        end
        "your code uses #{name}, which would no longer be installed" if name
      end

      def usage_blind_spot(gem_entry, gems, installed_anyway:)
        return "another gem may load them" if unused_assets(gem_entry).any?

        host = gems.find { |other| gem_entry.name.start_with?("#{other.name}-", "#{other.name}_") }
        return "it looks like a plugin of #{host.name}" if host

        library, = OPTIONAL_BACKENDS.find { |name, backends| backends.include?(gem_entry.name) && gemfile_parser.resolved_version(name) }
        return "#{library} uses it when it is installed" if library

        (undeclared_need(gem_entry, gems) unless installed_anyway) ||
          (TEMPLATE_GEMS.key?(gem_entry.name) && "another gem may have such files") ||
          (CALLED_GEMS.include?(gem_entry.name) && "a scan can miss calls of its methods") ||
          gem_metadata_resolver.usage_blind_spot(gem_entry.name, version_requirement: metadata_version(gem_entry)) ||
          unconfirmed_dependency(gem_entry) || (other_versions if installed_anyway) || missing_code
      end

      # The lockfile only tells what another gem installs in one of the combinations that Appraisal tests.
      def other_versions
        "it may be there for one of the Appraisals" if File.file?(File.join(config.project_root, "Appraisals"))
      end

      # Without the entry, the other gem would get a different version or the original instead of a fork.
      def adjusted_dependency(gem_entry, parent)
        return "it replaces the source of a dependency of #{parent}" if gemfile_parser.sets_source?(gem_entry)

        return "it chooses the build of a dependency of #{parent}" if gem_entry.options[:force_ruby_platform]
        return "it limits the version of a dependency of #{parent}" if gem_entry.pinned_version?

        "it can limit the version of a dependency of #{parent}" if gem_entry.version_varies?
      end

      def unconfirmed_dependency(gem_entry)
        return unless gemfile_parser.locked_versions.empty? && adjusted_dependency(gem_entry, nil)

        "only a lockfile shows whether it adjusts a dependency of another gem"
      end

      def missing_code
        return "the Gemfile could not be evaluated" unless gemfile_parser.evaluated?

        # Gemfiles in a directory of their own, such as gemfiles, belong to code that is elsewhere.
        gemfiles = [config.gemfile_path, "#{config.project_root}/Gemfile", "#{config.project_root}/gems.rb"]
        return "there is no Ruby code in the directory of the Gemfile" if (code_snapshot.files - gemfiles).all? { |path| CodeScanner.for_ci?(path, config.project_root) }

        path = code_snapshot.unreadable.first
        return "#{path.delete_prefix("#{config.project_root}/")} could not be read" if path

        missing_submodule
      end

      def missing_submodule
        settings = File.join(config.project_root, ".gitmodules")
        return unless File.file?(settings)

        path = File.read(settings, encoding: "utf-8").scrub.scan(/^\s*path\s*=\s*(.*\S)/).flatten.find do |directory|
          (directory.split("/") & UNREAD_DIRECTORIES).empty? && Dir.glob("#{directory}/*", base: config.project_root).empty?
        end
        "the Git submodule #{path} is not checked out" if path
      end

      # jwt 2.7 does not work without base64, which Ruby had when that version came out.
      def undeclared_loader(gem_entry, gems)
        return unless stdgems_client&.bundled_gem?(gem_entry.name)
        return if dependency_resolver&.find_parent(target: gem_entry.name, roots: gems.map(&:name), max_depth: Float::INFINITY)

        features = files_of_library(gem_entry.name)
        candidates = %i[requires_of native_requires_of].flat_map { |need| other_gems_with(need, features, gem_entry, gems) }.uniq
        candidates.find { |name| libraries_loaded_by(name, possible_requirers(gems)[name], features).any? }
      end

      # Gems may require others without declaring them, which only matters when nothing else installs those.
      def undeclared_need(gem_entry, gems)
        return "other gems may need it because it ships with Ruby" if stdgems_client&.bundled_gem?(gem_entry.name)
        return if gem_entry.development_group?

        requirer = other_gems_with(:requires_of, features_of(gem_entry), gem_entry, gems).first
        return "#{requirer} requires it without declaring the dependency" if requirer

        user = other_gems_with(:optional_constants_of, main_constants_of(gem_entry), gem_entry, gems).grep_v(MONITORING_GEMS).first
        return "#{user} uses it when it is installed" if user

        unknown = (uninspected_gems(gems) - [gem_entry.name]).first
        "#{unknown} may need it, but could not be inspected" if unknown
      end

      # Without a network, for example. The code of local gems is scanned together with that of the project.
      def uninspected_gems(gems)
        @needs_lock.synchronize do
          @uninspected_gems ||= gems.reject { |other| gemfile_parser.local?(other) }.select do |other|
            gem_metadata_resolver.requires_of(other.name, version_requirement: metadata_version(other)).nil?
          end.map(&:name)
        end
      end

      def other_gems_with(need, names, gem_entry, gems)
        needs_among(gems, need).values_at(*names).compact.flatten - [gem_entry.name]
      end

      # Maps each feature or constant to the gems that need it, including dependencies of gemspecs in the project.
      # All gems are inspected once, and only when needed.
      def needs_among(gems, need)
        @needs_lock.synchronize do
          @needs[need] ||= concurrent_filter_map(inspected_requirers(gems)) do |name, version|
            gem_metadata_resolver.public_send(need, name, version_requirement: version)&.map { |needed| [needed, name] }
          end.flatten(1).group_by(&:first).transform_values { |pairs| pairs.map(&:last) }
        end
      end

      def inspected_requirers(gems)
        possible_requirers(gems).tap { |versions| gem_metadata_resolver.inspect_installed(versions) }.to_a
      end

      # Dependencies count as well, such as activesupport, which requires connection_pool for one of its caches.
      def possible_requirers(gems)
        (code_snapshot.dependency_names.to_a | gemfile_parser.locked_versions.keys)
          .to_h { |name| [name, gemfile_parser.resolved_version(name)&.to_s] }
          .merge(gems.to_h { |gem_entry| [gem_entry.name, metadata_version(gem_entry)] })
      end

      def detail_for(gem_entry, blind_spot)
        asset = unused_assets(gem_entry).min_by(&:length)
        detail = if asset
                   "none of the assets of the gem, such as \"#{asset}\", is mentioned in the project"
                 elsif TEMPLATE_GEMS.key?(gem_entry.name)
                   "the project has no #{TEMPLATE_GEMS.fetch(gem_entry.name)} files, and its code does not mention the gem"
                 elsif gem_entry.development_group?
                   "no usage found in code (group :development / :test)"
                 else
                   "no require or constant reference was found in the scanned code"
                 end
        with_doubt(detail, blind_spot)
      end

      def with_doubt(detail, blind_spot)
        blind_spot ? "#{detail}; verify manually because #{blind_spot}" : detail
      end

      def known_dev_tool?(gem_name)
        KNOWN_DEV_TOOLS.include?(gem_name) || gem_name.match?(DEV_TOOL_FAMILIES)
      end

      def gem_used?(gem_entry, gems)
        gem_entry.groups.intersect?(PLUGIN_GROUPS) ||
          code_snapshot.dependency_used?(gem_entry.name) ||
          used_by_code?(gem_entry, gems) ||
          (autoloaded_gem?(gem_entry) && unused_assets(gem_entry).empty?) ||
          loads_railtie?(gem_entry, gems) ||
          renders_files?(gem_entry.name)
      end

      # The scan leaves out these directories, and takes "app.js.coffee.erb" for ERB.
      def renders_files?(gem_name)
        extensions = [TEMPLATE_GEMS[gem_name], *CodeScanner::ASSET_GEMS.select { |_extension, names| names.include?(gem_name) }.keys].compact.uniq
        extensions.any? do |extension|
          Dir.glob(["{app,lib}/assets/**/*#{extension}.erb", "vendor/{assets,engines,gems,plugins}/**/*#{extension}{,.erb}"], base: config.project_root).any?
        end
      end

      # Rails makes the assets of these gems available, but an application has to load them.
      def unused_assets(gem_entry)
        return [] if AUTOLOADED_GEMS.include?(gem_entry.name)

        uses_assets?(gem_entry) ? [] : assets_of(gem_entry)
      end

      # Sprockets also works without Rails.
      def uses_assets?(gem_entry)
        assets = assets_of(gem_entry)
        assets.any? && asset_references.any?(assets)
      end

      def assets_of(gem_entry)
        gem_metadata_resolver.assets_of(gem_entry.name, version_requirement: metadata_version(gem_entry))
      end

      # All that dotenv-rails does is to require dotenv, which then adds itself to Rails.
      def loads_railtie?(gem_entry, gems)
        # draper installs request_store, which has a railtie, but does nothing on its own.
        return false if TEMPLATE_GEMS.key?(gem_entry.name) || CALLED_GEMS.include?(gem_entry.name)

        dependencies = dependency_resolver ? dependency_resolver.dependencies_of(gem_entry.name) - gems.map(&:name) : []
        return false if dependencies.empty?

        required = gem_metadata_resolver.requires_of(gem_entry.name, version_requirement: metadata_version(gem_entry)) || []
        # The file of sassc-rails is sassc/rails.
        dependencies.select { |name| required.intersect?([name, name.tr("-", "/")]) }.any? do |name|
          dependency = GemEntry.new(name: name)
          loaded_by_rails?(name, metadata_version(dependency)) && unused_assets(dependency).empty?
        end
      end

      # Gems such as kaminari only bundle others, like kaminari-core, that hold the code.
      # Likewise, exiftool_vendored may be the only gem that brings in exiftool.
      def used_through_component?(gem_name, gems)
        dependencies = dependency_resolver ? dependency_resolver.dependencies_of(gem_name) : []
        components = dependencies.select do |name|
          name.start_with?("#{gem_name}-", "#{gem_name}_") ||
            (gem_name.start_with?("#{name}-", "#{name}_") && !installed_without?(gem_name, name, gems))
        end
        components.any? do |name|
          version = gemfile_parser.resolved_version(name)&.to_s
          used_through_package?(name, version) || loaded_by_rails?(name, version)
        end
      end

      def installed_without?(gem_name, dependency, gems)
        others = gems.map(&:name) - [gem_name]
        others.include?(dependency) || dependency_resolver.find_parent(target: dependency, roots: others, max_depth: Float::INFINITY)
      end
    end
  end
end
