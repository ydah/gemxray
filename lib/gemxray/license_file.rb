# frozen_string_literal: true

require "fileutils"
require "rubygems/package"
require "rubygems/remote_fetcher"
require "tmpdir"

module GemXray
  # Names the license from the text that a gem ships, for gems whose gemspec does not declare one.
  class LicenseFile
    FILE_PATTERN = /licen[cs]e|copying/i.freeze
    TEXTS = {
      "MIT" => /permission is hereby granted, free of charge, to any person obtaining a copy/i,
      "Apache-2.0" => /apache license,? version 2\.0/i,
      "WTFPL" => /do what the fuck you want to public license/i,
      "ISC" => %r{permission to use, copy, modify, and(?:/or)? distribute this software}i,
      "BSD-3-Clause" => /redistribution and use in source and binary forms.*\bneither the names?\b/i,
      "BSD-2-Clause" => /redistribution and use in source and binary forms(?!.*\bneither the names?\b)/i
    }.freeze
    RUBYGEMS_URL = "https://rubygems.org/"
    # This text names the licenses of GNU as well.
    MPL = /\A\W*mozilla public license,? version 2\.0\b.*\bsecondary license/i.freeze
    # Someone has to read these, because the text also depends on a version, an exception, or a choice.
    OTHER_TEXTS = /general public license|mozilla public license|advertising materials|same terms as ruby|dual[- ]licensed/i.freeze

    def initialize(cache_dir: Cache.directory("licenses"), http: HttpClient.new)
      @cache_dir = cache_dir
      @http = http
    end

    # Empty unless every license file consists of one well-known text.
    def licenses_in(directory)
      names = license_files(directory).map { |path| identify(File.read(path, encoding: "utf-8").scrub) }
      names.include?(nil) ? [] : names.uniq
    rescue SystemCallError
      []
    end

    # Empty as well when RubyGems.org has no package of that name and version.
    def licenses_of(gem_name, version)
      return [] unless Gem::Version.correct?(version.to_s)

      directory = File.join(cache_dir, "#{gem_name}-#{version}")
      unless File.directory?(directory)
        return [] unless http.reachable?(URI(RUBYGEMS_URL))

        download(gem_name, version, directory)
      end
      Cache.used(directory)
      licenses_in(directory)
    rescue Gem::Exception, SystemCallError, Zlib::Error
      []
    end

    private

    attr_reader :cache_dir, :http

    def license_files(directory)
      Dir.children(directory).grep(FILE_PATTERN).map { |name| File.join(directory, name) }.select { |path| File.file?(path) }
    end

    def identify(text)
      squeezed = text.gsub(/\s+/, " ")
      names = TEXTS.select { |_name, pattern| squeezed.match?(pattern) }.keys
      return "MPL-2.0" if names.empty? && squeezed.match?(MPL)

      names.first if names.one? && !squeezed.match?(OTHER_TEXTS)
    end

    # A published version never changes, so its license files are kept. The rename marks them as complete.
    def download(gem_name, version, directory)
      FileUtils.mkdir_p(cache_dir)
      Dir.mktmpdir("download", cache_dir) do |temporary|
        package = Gem::RemoteFetcher.fetcher.download(Gem::Specification.new(gem_name, version), RUBYGEMS_URL, temporary)
        content, kept = %w[content kept].map { |name| File.join(temporary, name).tap { |path| FileUtils.mkdir_p(path) } }
        Gem::Package.new(package).extract_files(content)
        FileUtils.cp(license_files(content), kept)
        File.rename(kept, directory)
      end
    end
  end
end
