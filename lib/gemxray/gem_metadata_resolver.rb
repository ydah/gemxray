# frozen_string_literal: true

require "digest/sha2"
require "etc"
require "fileutils"
require "json"
require "rubygems/package"
require "rubygems/remote_fetcher"
require "rubygems/spec_fetcher"
require "uri"

module GemXray
  class GemMetadataResolver
    # Matching the line break is much faster than ^, so the content needs a leading one.
    CONSTANT_PATTERN = /\n([ \t]*+)(?:(?:class|module)[ \t]+(?:::)?([A-Z]\w*(?:::[A-Z]\w*)*)|end\b)/.freeze
    RAILTIE_PATTERN = /Rails::(?:Railtie|Engine)/.freeze
    # A method outside of any module, such as "def tp", can be called everywhere.
    EXTENSION_PATTERN = /\bActiveSupport\.on_load\b|<\s*(?:::)?ActiveModel::(?:Each)?Validator\b|\b(?!singleton_class)\w*(?:class|klass)\.prepend\b|
                         \ndef[ ](?!self\.)[a-z]/x.freeze
    # Whatever matches the pattern contains one of these. Few files do, and looking for them is much faster.
    EXTENSION_HINTS = ["\ndef ", "ActiveSupport.on_load", "Validator", "lass.prepend"].freeze
    EXTENDED_PATTERN = /(?<![$:\w])(?:::)?([A-Z][\w:]*)\.(?:singleton_class\.)?(?:(?:public_)?send\(?\s*:)?(?:include|prepend|extend|class_eval)\b(?!\?)|
                        \bclass\s*<<\s*(?:::)?([A-Z][\w:]*)/x.freeze
    # Calls such as Host.register(Plugin), settings such as Tool.command = "path", and lists such as Host.extensions << Plugin.
    REGISTRATION_PATTERN = /\b([A-Z][\w:]*)\.(?:add_|register)\w*|\n[ \t]*+([A-Z][\w:]*)\.\w+[ \t]*(?:=(?![=~>])|<<)/.freeze
    ASSIGNED_CONSTANT_PATTERN = /\n[ \t]*+([A-Z]\w*)[ \t]*=/.freeze
    METHOD_DEFINITION_PATTERN = /(?:\bdef (?:self\.)?|\balias(?:_method)?[ (]+:?|\bMatchers\.define[ (]+:)([a-z][a-z0-9]*_\w+)/.freeze
    # Asks for a library that may be there: defined?(Elasticsearch::Client).
    OPTIONAL_CONSTANT_PATTERN = /\bdefined\?[\s(]*(?:::)?([A-Z]\w*(?:::[A-Z]\w*)*)/.freeze
    # The files that Rails takes from a gem without any Ruby code: "vendor/assets/javascripts/select2.js".
    ENGINE_FILES = "{app,assets,config,lib/assets,vendor/assets}/**/*"
    ASSET_PATTERN = %r{\A(?:(?:app|lib|vendor)/)?assets/[^/]+/(.+\.\w+)\z}.freeze
    # These also have a few helpers, but do nothing without a call of them or a mention of their assets.
    WIDGET_GEMS = %w[
      best_in_place bootstrap-sass bootstrap_form chartkick cocoon font-awesome-rails font-awesome-sass jquery-rails local_time nested_form_fields
    ].freeze
    ANY_METHOD_PATTERN = /\bdef (?:self\.)?([\w?!]+)/.freeze
    # Gems with assets often have methods that tell where the files are or register them.
    ASSET_METHOD_PATTERN = /\A(?:load!|\w+_path|\w+\?|register_\w+)\z/.freeze
    MAX_FILES = 500
    MAX_FAILURES = 3
    # Starting a process only pays off for several gems.
    MIN_GEMS_PER_PROCESS = 10
    MANIFEST = ".gemxray.json"
    # Many gems reopen these, so only their members identify a particular gem.
    SHARED_NAMESPACES = %w[
      ActionCable ActionController ActionDispatch ActionMailer ActionPack ActionText ActionView ActiveJob ActiveModel
      ActiveRecord ActiveStorage ActiveSupport Rack Rails
    ].freeze
    # Rails finds what gems add here by itself, whereas Rack middleware has to be named.
    RAILS_NAMESPACES = (SHARED_NAMESPACES - %w[Rack Rails]).map { |name| "#{name}::" }.freeze
    NATIVE_REQUIRE_PATTERN = /^[^\/\n]*\brb_require\("([^"]+)"\)/.freeze
    NATIVE_FILES = "ext/{,*/}*.{c,cc,cpp}"
    Profile = Struct.new(:require_paths, :requires, :native_requires, :optional_constants, :executables, :constants, :method_names, :railtie, :extends_others,
                         :assets,
                         keyword_init: true)
    RemotePackage = Struct.new(:full_gem_path, :require_paths, :executables, :engine_files, :native_requires, keyword_init: true)

    def initialize(cache_dir: Cache.directory("gem_metadata"),
                   spec_fetcher: Gem::SpecFetcher.fetcher,
                   remote_fetcher: nil, unpublished: [], github_revisions: {}, http: HttpClient.new)
      @cache_dir = cache_dir
      @spec_fetcher = spec_fetcher
      @remote_fetcher = remote_fetcher
      @unpublished = unpublished
      @github_revisions = github_revisions
      @github_source = GithubSource.new(cache_dir: File.join(cache_dir, "github"))
      @http = http
      @profiles = {}
      @installed_specs = {}
      @unreachable = []
      @fetchers = Queue.new
      @spec_lookup = Mutex.new
      @gem_locks = Hash.new { |locks, gem_name| locks[gem_name] = Mutex.new }
      @gem_locks_guard = Mutex.new
    end

    def warnings
      return [] if @unreachable.empty?

      names = @unreachable.uniq.sort
      ["#{names.length} #{names.one? ? 'gem' : 'gems'} could not be downloaded for inspection, so findings about them are less certain: #{names.join(', ')}"]
    end

    def constant_candidates_for(gem_name, version_requirement: nil)
      profile = profile_for(gem_name, version_requirement)
      (default_constant_candidates(gem_name) + (profile ? profile.constants : [])).uniq
    end

    # The paths that can be passed to +require+ once the gem is loaded.
    def require_paths_for(gem_name, version_requirement: nil)
      profile_for(gem_name, version_requirement)&.require_paths || []
    end

    # What the code of the gem itself requires, or nil when the gem could not be inspected.
    def requires_of(gem_name, version_requirement: nil)
      profile_for(gem_name, version_requirement)&.requires
    end

    # What its extension in C requires.
    def native_requires_of(gem_name, version_requirement: nil)
      profile_for(gem_name, version_requirement)&.native_requires || []
    end

    # The directories in which +require+ finds the files of the gem.
    def load_paths_of(gem_name, version_requirement: nil)
      return [] unless profile_for(gem_name, version_requirement)

      source = installed_spec_for(gem_name, version_requirement) || extracted_package(gem_name, version_requirement)
      source ? source.require_paths.map { |path| File.expand_path(path, source.full_gem_path) } : []
    end

    # The constants for which the gem checks whether they exist, or nil when the gem could not be inspected.
    def optional_constants_of(gem_name, version_requirement: nil)
      profile_for(gem_name, version_requirement)&.optional_constants
    end

    def executables_for(gem_name, version_requirement: nil)
      profile_for(gem_name, version_requirement)&.executables || []
    end

    # Methods such as has_closure_tree that share a word with the name of the gem, which rules out chance matches.
    def characteristic_methods_for(gem_name, version_requirement: nil)
      words = gem_name.downcase.split(/[-_]/).select { |word| word.length >= 4 }
      names = methods_of(gem_name, version_requirement: version_requirement)
      names.select { |name| words.any? { |word| name.delete("_").include?(word) } }
    end

    def methods_of(gem_name, version_requirement: nil)
      profile_for(gem_name, version_requirement)&.method_names || []
    end

    # The first scan reads the code of all gems, so several processes fill the cache together.
    # It does not matter if one of them fails, because every gem that is not in the cache is inspected when it is needed.
    def inspect_installed(versions)
      return unless Process.respond_to?(:fork)

      sources = versions.filter_map { |name, version| installed_spec_for(name, version) }.reject { |source| File.exist?(profile_path(source)) }
      count = [Etc.nprocessors, CodeScanner::MAX_PROCESSES, sources.length / MIN_GEMS_PER_PROCESS].min
      return if count < 2

      sources.each_with_index.group_by { |_source, index| index % count }.each_value.map do |group|
        fork do
          group.each { |source, _index| build_profile(source) }
        ensure
          # Leaves out at_exit handlers, which belong to the parent.
          exit!(true)
        end
      end.each { |pid| Process.wait(pid) }
    end

    def railtie?(gem_name, version_requirement: nil)
      profile_for(gem_name, version_requirement)&.railtie || false
    end

    # The names of the JavaScript, CSS, and image files of a gem that has little else to offer, or an empty list.
    def assets_of(gem_name, version_requirement: nil)
      profile_for(gem_name, version_requirement)&.assets || []
    end

    # Explains why a missing reference does not prove that the gem is unused, or nil when it does.
    def usage_blind_spot(gem_name, version_requirement: nil)
      profile = profile_for(gem_name, version_requirement)
      return "the gem could not be inspected and may not be installed" unless profile
      return "the gem contains no Ruby code" if profile.require_paths.empty?

      reasons = [
        ("the gem extends other code, which a scan cannot trace" if profile.extends_others || profile.constants.empty?),
        ("someone may run its command #{profile.executables.first} by hand" if profile.executables.any?),
        ("it extends the command gem, which someone may run by hand" if profile.require_paths.include?("rubygems_plugin"))
      ].compact
      reasons.join(", and ") if reasons.any?
    end

    private

    attr_reader :cache_dir, :spec_fetcher, :remote_fetcher, :http

    def cache_key(gem_name, version_requirement)
      "#{gem_name}@#{version_requirement || 'latest'}"
    end

    # nil when the gem is neither installed nor downloadable.
    def profile_for(gem_name, version_requirement)
      key = cache_key(gem_name, version_requirement)
      # Threads that ask for the same gem would otherwise unpack it into the same directory.
      @gem_locks_guard.synchronize { @gem_locks[gem_name] }.synchronize do
        return @profiles[key] if @profiles.key?(key)

        source = installed_spec_for(gem_name, version_requirement) || remote_package_for(gem_name, version_requirement)
        @profiles[key] = source && build_profile(source)
      end
    end

    def build_profile(source)
      # The files of a package in the cache never change after its manifest was written.
      return cached_profile(source, [[source.full_gem_path, MANIFEST]]) { inspect_files(source, files_of(source)) } if source.is_a?(RemotePackage)

      # Neither do those of an installed gem, unless RubyGems installs it again. Looking at all of them takes longer than the rest of a scan.
      if installed_by_rubygems?(source)
        return cached_profile(source, [[source.loaded_from, ""], [source.full_gem_path, ""]]) { inspect_files(source, files_of(source)) }
      end

      files = files_of(source)
      cached_profile(source, files) { inspect_files(source, files) }
    end

    # Bundler finds gems with "path:" or "git:" elsewhere, and their code can change.
    def installed_by_rubygems?(source)
      source.is_a?(Gem::Specification) && !source.loaded_from.nil? && source.loaded_from == source.spec_file && !source.default_gem?
    end

    def files_of(source)
      all_files_of(source).first(MAX_FILES)
    end

    def all_files_of(source)
      # An installed gem with a C extension also has an absolute path to its compiled files.
      roots = source.require_paths.map { |path| File.expand_path(path, source.full_gem_path) }
      roots.flat_map { |root| Dir.glob("**/*.rb", base: root).map { |path| [root, path] } }
    end

    # Reading the code of all gems takes most of the time of a scan, whereas it hardly ever changes.
    def cached_profile(source, files)
      path = profile_path(source)
      fingerprint = fingerprint_of(source, files)
      cached = read_profile(path)
      return Profile.new(**cached[:profile]) if cached && cached[:fingerprint] == fingerprint

      yield.tap { |profile| write_profile(path, fingerprint: fingerprint, profile: profile.to_h) }
    end

    def profile_path(source)
      File.join(cache_dir, "profiles", "#{File.basename(source.full_gem_path)}.json")
    end

    # The result also depends on the constants of the running Ruby.
    def fingerprint_of(source, files)
      stats = files.map do |root, path|
        stat = File.stat(path.empty? ? root : File.join(root, path))
        [path, stat.size, stat.mtime.to_r.to_s]
      rescue SystemCallError
        [path]
      end
      Digest::SHA256.hexdigest([VERSION, RUBY_VERSION, Profile.members, Array(source.executables), stats].inspect)
    end

    def read_profile(path)
      Cache.used(path)
      JSON.parse(File.read(path, encoding: "utf-8"), symbolize_names: true)
    rescue SystemCallError, JSON::ParserError
      nil
    end

    def write_profile(path, content)
      FileUtils.mkdir_p(File.dirname(path))
      temporary = "#{path}.#{Process.pid}"
      File.write(temporary, JSON.generate(content))
      File.rename(temporary, path)
    rescue SystemCallError, JSON::JSONError
      nil
    end

    def inspect_files(source, files)
      contents = code_in(files)

      # "Net" merely holds Net::IMAP, whereas a reopened Enumerable without members of its own is an extension.
      shared, constants = contents.flat_map { |content| extract_constants(content) }.uniq.partition { |name| shared?(name) }

      # The directory is "devise-4.9.4".
      own_name = [File.basename(source.full_gem_path)[/\A[a-z]\w*/]]
      railtie = contents.any? { |content| content.match?(RAILTIE_PATTERN) }
      extends_others = extends_others?(contents, shared, constants)
      Profile.new(
        require_paths: files.map { |_root, path| path.delete_suffix(".rb") },
        # The file that needs a library can be any of the hundreds in rubocop.
        requires: (contents + code_in(all_files_of(source).drop(MAX_FILES))).flat_map { |content| content.scan(CodeScanner::REQUIRE_PATTERN).flatten.compact }.uniq,
        native_requires: source.is_a?(RemotePackage) ? source.native_requires : native_requires_in(source.full_gem_path),
        optional_constants: contents.flat_map { |content| content.scan(OPTIONAL_CONSTANT_PATTERN).flatten }.uniq,
        executables: Array(source.executables),
        constants: constants,
        # A single word says little, unless it is the name of the gem, as in "devise :recoverable".
        method_names: contents.flat_map { |content| content.scan(METHOD_DEFINITION_PATTERN).flatten + (content.scan(ANY_METHOD_PATTERN).flatten & own_name) }.uniq,
        railtie: railtie,
        extends_others: extends_others,
        assets: widget?(source) || (railtie && !extends_others) ? assets_in(source, contents) : []
      )
    end

    def native_requires_in(directory)
      Dir.glob(NATIVE_FILES, base: directory).flat_map { |path| read_source(File.join(directory, path)).to_s.scan(NATIVE_REQUIRE_PATTERN).flatten }.uniq
    end

    # RubyGems could only extract all of "ext", which holds thousands of files in some gems.
    def native_requires_of_package(gem_path)
      requires = []
      File.open(gem_path, "rb") do |file|
        Gem::Package::TarReader.new(file).seek("data.tar.gz") do |data|
          Zlib::GzipReader.wrap(data) do |content|
            Gem::Package::TarReader.new(content).each do |entry|
              next unless File.fnmatch?(NATIVE_FILES, entry.full_name, File::FNM_EXTGLOB | File::FNM_PATHNAME)

              requires.concat(entry.read.to_s.dup.force_encoding("utf-8").scrub.scan(NATIVE_REQUIRE_PATTERN).flatten)
            end
          end
        end
      end
      requires.uniq
    end

    def extends_others?(contents, shared, constants)
      constants.any? { |name| name.start_with?(*RAILS_NAMESPACES) } ||
        shared.any? { |name| constants.none? { |constant| constant.start_with?("#{name}::") } } ||
        contents.any? { |content| EXTENSION_HINTS.any? { |hint| content.include?(hint) } && content.match?(EXTENSION_PATTERN) } ||
        # Many gems notice forks through Process, which nobody relies on.
        (contents.flat_map { |content| content.scan(EXTENDED_PATTERN).flatten.compact } - constants - %w[Process]).any? ||
        registers_elsewhere?(contents, constants)
    end

    # Examples in comments and generators do nothing in an application.
    def code_in(files)
      files.reject { |_root, path| path.match?(%r{(?:\A|/)generators/}) }.filter_map do |root, path|
        content = read_source(File.join(root, path))
        "\n#{content}".gsub(CodeScanner::COMMENT_LINE_PATTERN, "\n") if content
      end
    end

    # Commands that update the assets do not matter to an application.
    def assets_in(source, contents)
      files = source.is_a?(RemotePackage) ? source.engine_files : engine_files_in(source.full_gem_path)
      assets = files.map { |path| path[ASSET_PATTERN, 1] }
      return assets.compact.map { |path| AssetReferences.name_of(path) }.uniq if widget?(source)

      code = contents.reject { |content| content.match?(/<\s*(?:::)?Thor\b/) }
      return [] unless code.flat_map { |content| content.scan(ANY_METHOD_PATTERN).flatten }.all? { |name| name.match?(ASSET_METHOD_PATTERN) }

      # Views, helpers, and translations of an engine work without being mentioned.
      assets.all? ? assets.map { |path| AssetReferences.name_of(path) }.uniq : []
    end

    # The directory usually ends with the version, or with the commit for a gem from Git.
    def widget?(source)
      directory = File.basename(source.full_gem_path)
      WIDGET_GEMS.intersect?([directory, directory.rpartition("-").first])
    end

    def engine_files_in(directory)
      Dir.glob(ENGINE_FILES, base: directory).select { |path| File.file?(File.join(directory, path)) }
    end

    # A gem that adds itself to the registry of another library is used under the name it registers.
    # Telling I18n or Hanami where the files of the gem are does not mean that they are used.
    def registers_elsewhere?(contents, constants)
      others = contents.flat_map { |content| content.scan(REGISTRATION_PATTERN).flatten.compact }.uniq -
               constants.flat_map { |name| [name, name.split("::").last] } - %w[I18n Hanami::Assets]
      others.any? && (others - contents.flat_map { |content| content.scan(ASSIGNED_CONSTANT_PATTERN).flatten }).any?
    end

    def installed_spec_for(gem_name, version_requirement)
      key = cache_key(gem_name, version_requirement)
      return @installed_specs[key] if @installed_specs.key?(key)

      requirement = build_requirement(version_requirement)
      @installed_specs[key] = Gem::Specification.find_all_by_name(gem_name).find do |spec|
        requirement.satisfied_by?(spec.version) && complete?(spec)
      end
    end

    # The code of a gem that ships with Ruby can be elsewhere, together with that of all others. Its own directory is empty then.
    # Others, such as rails and sorbet-static, have no Ruby code at all, and packages with programs in them can be large.
    def complete?(spec)
      directory = spec.full_gem_path
      spec.require_paths.any? { |path| Dir.exist?(File.expand_path(path, directory)) } ||
        (installed_by_rubygems?(spec) && Dir.exist?(directory) && !Dir.empty?(directory))
    end

    def remote_package_for(gem_name, version_requirement)
      # A fork can have the version of a release, but not its code.
      github = @github_revisions[gem_name]
      return reach(gem_name) { @github_source.package(gem_name, *github) } if github

      extracted = extracted_package(gem_name, version_requirement)
      return extracted if extracted
      return (newest_extracted_package(gem_name) unless version_requirement) if @unpublished.include?(gem_name)

      reach(gem_name) do
        raise SocketError unless http.reachable?(URI(Gem.sources.first.uri.to_s))

        package_by_version(gem_name, version_requirement) ||
          newest_package(gem_name, version_requirement) ||
          package_from_index(gem_name, version_requirement)
      end
    end

    # Stops asking after a few failures, because every further one can take until the timeout.
    def reach(gem_name)
      return yield if @unreachable.length < MAX_FAILURES

      @unreachable << gem_name
      nil
    rescue Gem::RemoteFetcher::FetchError, SystemCallError, SocketError, IOError, Timeout::Error, OpenSSL::SSL::SSLError
      @unreachable << gem_name
      nil
    rescue StandardError
      nil
    end

    # The file name follows from the version, which saves downloading and searching the index of all gems.
    def package_by_version(gem_name, version)
      return unless exact_version?(version)

      download(Gem::Specification.new(gem_name, version), Gem.sources.first.uri)
    rescue Gem::RemoteFetcher::FetchError
      nil
    end

    # Asks for the versions of a single gem, because the index of all gems takes seconds to load.
    def newest_package(gem_name, version_requirement)
      return if exact_version?(version_requirement) || Gem.sources.first.uri.host != "rubygems.org"

      requirement = build_requirement(version_requirement)
      version = PublishedGems.new(http).versions(gem_name).reject(&:prerelease?).select { |item| requirement.satisfied_by?(item) }.max&.to_s
      extracted_package(gem_name, version) || package_by_version(gem_name, version)
    rescue Gem::RemoteFetcher::FetchError
      nil
    end

    def package_from_index(gem_name, version_requirement)
      dependency = Gem::Dependency.new(gem_name, build_requirement(version_requirement))
      found, errors = @spec_lookup.synchronize { spec_fetcher.spec_for_dependency(dependency) }
      if found.empty?
        @unreachable << gem_name if errors.any? { |error| error.is_a?(Gem::SourceFetchProblem) }
        return
      end

      spec, source = found.max_by { |(remote_spec, _)| remote_spec.version }
      download(spec, source.uri)
    end

    def download(spec, source_uri)
      # RubyGems silently downloads into the user's gem directory when the target does not exist.
      FileUtils.mkdir_p(cache_download_dir)
      unpack_gem(spec, with_fetcher { |fetcher| fetcher.download(spec, source_uri, cache_download_dir) })
    ensure
      FileUtils.rm_f(File.join(cache_download_dir, "cache", spec.file_name))
    end

    # A fetcher only has a single connection, so that threads sharing one would wait for each other.
    def with_fetcher
      return yield remote_fetcher if remote_fetcher

      fetcher = idle_fetcher || Gem::RemoteFetcher.new(Gem.configuration[:http_proxy])
      yield fetcher
    ensure
      @fetchers << fetcher if fetcher
    end

    def idle_fetcher
      @fetchers.pop(true)
    rescue ThreadError
      nil
    end

    def exact_version?(value)
      value && Gem::Version.correct?(value)
    end

    # A locked version never changes, so a package that was unpacked before needs no lookup in the remote index.
    def extracted_package(gem_name, version_requirement)
      return unless exact_version?(version_requirement)

      directory = File.join(cache_extract_dir, "#{gem_name}-#{version_requirement}")
      return read_package(directory) if File.file?(File.join(directory, MANIFEST))

      # A package for one platform: "nokogiri-1.19.0-arm64-darwin".
      manifest = Dir["#{directory}-*/#{MANIFEST}"].first
      read_package(File.dirname(manifest)) if manifest
    end

    # Nobody knows the version of a gem that is no longer in the bundle, but an earlier scan may have read it.
    def newest_extracted_package(gem_name)
      directories = Dir["#{File.join(cache_extract_dir, gem_name)}-*/#{MANIFEST}"].to_h do |path|
        directory = File.dirname(path)
        [directory, File.basename(directory).delete_prefix("#{gem_name}-")[/\A\d+(?:\.\w+)*(?=-|\z)/]]
      end
      newest = directories.compact.max_by { |_directory, version| Gem::Version.new(version) }
      read_package(newest.first) if newest
    end

    def read_package(directory)
      manifest = JSON.parse(File.read(File.join(directory, MANIFEST), encoding: "utf-8"))
      Cache.used(directory)
      RemotePackage.new(
        full_gem_path: directory,
        require_paths: manifest.fetch("require_paths"),
        executables: manifest.fetch("executables"),
        engine_files: manifest.fetch("engine_files"),
        native_requires: manifest.fetch("native_requires", [])
      )
    rescue SystemCallError, JSON::ParserError, KeyError
      nil
    end

    # The manifest is written last, so its presence also marks a complete extraction.
    def unpack_gem(spec, gem_path)
      directory = File.join(cache_extract_dir, spec.full_name)
      package = read_package(directory)
      return package if package

      FileUtils.rm_rf(directory)
      FileUtils.mkdir_p(directory)
      gem_package = Gem::Package.new(gem_path)
      spec = gem_package.spec
      # Only the Ruby code is inspected. In this pattern "*" also matches slashes.
      engine_files = spec.files.select { |path| File.fnmatch?(ENGINE_FILES, path, File::FNM_EXTGLOB | File::FNM_PATHNAME) }
      spec.require_paths.each { |path| gem_package.extract_files(directory, path == "." ? "*.rb" : "#{path.chomp('/')}/*.rb") }
      File.write(File.join(directory, MANIFEST),
                 JSON.generate(require_paths: Array(spec.require_paths), executables: Array(spec.executables),
                               engine_files: engine_files, native_requires: spec.extensions.any? ? native_requires_of_package(gem_path) : []))
      read_package(directory)
    end

    def cache_download_dir
      File.join(cache_dir, "downloads")
    end

    def cache_extract_dir
      File.join(cache_dir, "extracted")
    end

    def build_requirement(version_requirement)
      Gem::Requirement.new((version_requirement || ">= 0").split(","))
    rescue ArgumentError
      Gem::Requirement.default
    end

    def default_constant_candidates(gem_name)
      segments = gem_name.split(%r{[/_-]}).reject(&:empty?)
      return [] if segments.empty?

      camelized = segments.map { |segment| camelize(segment) }
      [camelized.join, camelized.join("::")].uniq
    end

    # Indentation gives the nesting, which avoids parsing every file of a gem.
    def extract_constants(content)
      nesting = []
      "\n#{content}".scan(CONSTANT_PATTERN).filter_map do |indent, name|
        nesting.pop while nesting.any? && nesting.last.first >= indent.length
        next unless name

        nesting.push([indent.length, name])
        nesting.map(&:last).join("::")
      end
    end

    # Constants that already exist here belong to Ruby itself rather than to the gem.
    def shared?(name)
      !name.include?("::") && (SHARED_NAMESPACES.include?(name) || Object.const_defined?(name))
    end

    def read_source(path)
      File.read(path, encoding: "utf-8").scrub
    rescue SystemCallError
      nil
    end

    def camelize(value)
      value.split("_").map { |part| part[0]&.upcase.to_s + part[1..] }.join
    end
  end
end
