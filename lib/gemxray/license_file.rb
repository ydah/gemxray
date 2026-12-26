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
    # Many licenses only add a condition to one of these texts. Real files differ from the standard text by a few words,
    # such as the name of the author, and other licenses by nine or more.
    COMPARED_TEXTS = %w[MIT ISC BSD-3-Clause BSD-2-Clause].freeze
    START_OF_TEXT = /permission is hereby granted, free|permission to use, copy, modify|redistribution and use in source/i.freeze
    MAX_DIFFERENT_WORDS = 8
    # The next copy of a text starts with these lines.
    TITLE_LINE = /
      ^[^\w\n]*(?:
        (?:(?:portions\ )?copyright\b(?=[^\n]*(?:\(?c\)|©|\d{4}))|\(c\)|©)(?:(?!#{START_OF_TEXT}).)* |
        (?:the\ )?mit\ license(?:\ \(mit\))?[^\w\n]*$
      )
    /ix.freeze
    # A limit can also be in the line of the copyright.
    LIMITED_USE = /commercial(?:ly)?\ (?:us|purpos|licen|(?:re)?distribut|product|application)|\b(?:buy|purchase|paid)\ (?:an?\ |the\ )?(?:\w+\ )?licen[cs]e|
                   \b(?:personal|private|internal|educational|academic|evaluation|non-?profit)\ (?:use|usage|purposes?)\b|\bnot\ for\ use\ by\b/ix.freeze
    # None of the compared texts has these words, but the name of an author can.
    OTHER_EDITION = /\bcommercial|\benterprise\b/i.freeze
    RUBYGEMS_URL = "https://rubygems.org/"
    # This text names the licenses of GNU as well.
    MPL = /\A\W*mozilla public license,? version 2\.0\b.*\bsecondary license/i.freeze
    # Someone has to read these, because the text also depends on a version, an exception, or a choice.
    OTHER_TEXTS = /general\ public\ license|mozilla\ public\ license|advertising\ materials|same\ terms\ as\ ruby|dual[-\ ]licensed|
                   functional\ source\ license|business\ source\ license|commons\ clause|elastic\ license|server\ side\ public\ license|solderpad/ix.freeze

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
      return if text.gsub(/\s+/, " ").match?(LIMITED_USE)

      squeezed = text.gsub(/\r\n?/, "\n").gsub(TITLE_LINE, "").gsub(/\s+/, " ")
      names = TEXTS.select { |_name, pattern| squeezed.match?(pattern) }.keys
      return "MPL-2.0" if names.empty? && squeezed.match?(MPL)

      names.first if names.one? && !squeezed.match?(OTHER_TEXTS) && standard?(names.first, squeezed)
    end

    # A file can have the same text several times, with another copyright each.
    def standard?(name, text)
      return true unless COMPARED_TEXTS.include?(name)
      return false if text.match?(OTHER_EDITION)

      standard = File.read(File.join(GemXray.root, "data", "licenses", "#{name}.txt"), encoding: "utf-8").gsub(/\s+/, " ")
      expected, *actual = [standard, text].flat_map { |content| words_of_texts_in(content) }
      actual.all? { |words| different_words(expected, words) <= MAX_DIFFERENT_WORDS && different_words(words, expected) <= MAX_DIFFERENT_WORDS }
    end

    # The title and the copyright come before the start of the text.
    def words_of_texts_in(content)
      content.scan(/#{START_OF_TEXT}.*?(?=#{START_OF_TEXT}|\z)/).map { |text| text.downcase.scan(/[a-z0-9]+/).tally }
    end

    def different_words(words, others)
      words.sum { |word, count| [count - others.fetch(word, 0), 0].max }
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
