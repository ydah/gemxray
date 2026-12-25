# frozen_string_literal: true

require "fileutils"
require "rubygems/package"
require "stringio"
require "tmpdir"
require "uri"
require "zlib"

module GemXray
  # The Ruby code and license files of gems that the lockfile takes from GitHub, for the ones that are not installed.
  class GithubSource
    # Archives of single gems take up to a few megabytes. Rails takes 19, and is not worth the wait.
    MAX_SIZE = 10 * 1024 * 1024
    FILE_PATTERN = %r{(?:\A|/)(?:lib/.+\.rb|(?:exe|bin)/[^/]+|[^/]+\.gemspec|[^/]*(?:licen[cs]e|copying)[^/]*)\z}i.freeze
    DEVELOPMENT_COMMANDS = %w[appraisal bundle console rails rake release rspec rubocop setup test].freeze
    Package = Struct.new(:full_gem_path, :require_paths, :executables, :gemspec_path, keyword_init: true)

    def initialize(cache_dir: File.join(Dir.home, ".gemxray", "cache", "gem_metadata", "github"), base_url: "https://codeload.github.com")
      @cache_dir = cache_dir
      @base_url = base_url
      @locks = Hash.new { |locks, directory| locks[directory] = Mutex.new }
      @locks_guard = Mutex.new
    end

    # The gemspec only tells where the gem is, because evaluating it would run code that the user has not installed.
    def package(gem_name, owner_repo, revision)
      return unless revision.to_s.match?(/\A\h{40}\z/)

      directory = File.join(cache_dir, "#{owner_repo.tr('/', '-')}-#{revision}")
      # Several gems can come from one repository.
      @locks_guard.synchronize { @locks[directory] }.synchronize do
        download("#{@base_url}/#{owner_repo}/tar.gz/#{revision}", directory) unless File.directory?(directory)
      end
      Cache.used(directory)
      gemspecs = Dir.glob("{,*/,*/*/}*.gemspec", base: directory)
      # The file of cocoapods-deintegrate is cocoapods_deintegrate.gemspec, for example.
      gemspec = gemspecs.find { |path| File.basename(path, ".gemspec") == gem_name } || (gemspecs.first if gemspecs.one?)
      return unless gemspec

      root = File.expand_path(File.dirname(gemspec), directory)
      Package.new(full_gem_path: root, require_paths: ["lib"], executables: executables_in(root), gemspec_path: File.expand_path(gemspec, directory))
    end

    private

    attr_reader :cache_dir

    def executables_in(root)
      Dir.glob("{exe,bin}/*", base: root).map { |path| File.basename(path) }.uniq - DEVELOPMENT_COMMANDS
    end

    # A revision never changes, so the files are kept. The rename marks them as complete.
    # An archive that is too large leaves an empty directory, so that it is not tried again.
    def download(url, directory)
      archive = fetch(URI(url))
      return unless archive

      FileUtils.mkdir_p(cache_dir)
      Dir.mktmpdir("download", cache_dir) do |temporary|
        content = File.join(temporary, "content")
        FileUtils.mkdir_p(content)
        unpack(archive, content) if archive.bytesize <= MAX_SIZE
        File.rename(content, directory)
      end
    rescue Errno::ENOTEMPTY, Errno::EEXIST
      # Another analyzer was faster.
    end

    # nil when the repository is private or gone. Stops as soon as the archive is too large.
    def fetch(uri)
      HttpClient.start(uri, open_timeout: HttpClient::TIMEOUT, read_timeout: HttpClient::TIMEOUT) do |connection|
        connection.request_get(uri.request_uri, "User-Agent" => "gemxray/#{VERSION}") do |response|
          return unless response.is_a?(Net::HTTPSuccess)

          archive = +""
          response.read_body do |chunk|
            archive << chunk
            return archive if archive.bytesize > MAX_SIZE
          end
          return archive
        end
      end
    end

    # Links are left out, and so are names that would lead out of the directory. On Windows, a backslash separates directories, too.
    def unpack(archive, directory)
      Gem::Package::TarReader.new(Zlib::GzipReader.new(StringIO.new(archive))).each do |entry|
        path = entry.full_name.split("/", 2).last
        next unless entry.file? && path.match?(FILE_PATTERN) && !path.split(%r{[/\\]}).include?("..")

        target = File.join(directory, path)
        FileUtils.mkdir_p(File.dirname(target))
        File.binwrite(target, entry.read.to_s)
      end
    end
  end
end
