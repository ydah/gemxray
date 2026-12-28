# frozen_string_literal: true

require "set"

module GemXray
  # The names of JavaScript, CSS, and image files that a project mentions, such as "select2" in "//= require select2".
  class AssetReferences
    FILE_PATTERN = /\.(?:rb|erb|haml|slim|arb|js|cjs|mjs|jsx|ts|tsx|vue|coffee|es6|css|scss|sass|less|styl)\z/.freeze
    DIRECTIVE_PATTERN = /=[ \t]*(?:require|link|depend_on|stub)\w*[ \t]+["']?([^\s"']+)/.freeze
    # Sass and CSS do not need quotes.
    IMPORT_PATTERN = %r{(?:@import[ \t]+|\burl\([ \t]*)([\w@./-]+)}.freeze
    # Strings, also up to the first variable in them: "flags/#{country}.png".
    STRING_PATTERN = %r{["']([\w@.*/~-]+)(?:["']|\#\{)}.freeze
    # javascript_include_tag :select2
    TAG_PATTERN = /_tag\b([^\n]*)/.freeze
    LIST_PATTERN = /%w[\[({]([^\])}]*)/.freeze
    EXTENSIONS = /(?:\.(?:min|js|css|scss|sass|less|styl|coffee|es6|erb|map|png|gif|jpe?g|svg|ico|cur|woff2?|ttf|otf|eot))+\z/.freeze

    # "vendor/select2/_core.scss" is "vendor/select2/core" in an import.
    def self.name_of(path)
      path.sub(EXTENSIONS, "").sub(%r{(\A|/)_(?=[^/]*\z)}, '\1')
    end

    def initialize(config)
      @config = config
      @lock = Mutex.new
      @references = {}
    end

    # A directory of files can be loaded as a whole: "@import 'select2/*'", or "select2" for select2/index.js.
    def any?(names)
      wanted = names.flat_map do |name|
        segments = name.split("/")
        segments.each_index.map { |index| segments[0..index].join("/") }
      end
      references.any? { |known| wanted.any? { |name| known.include?(name) } }
    end

    private

    attr_reader :config

    # Reading the files takes a while, so the many Ruby files are only read for names that the others do not have.
    def references
      [false, true].lazy.map do |ruby|
        @lock.synchronize { @references[ruby] ||= names_in_all(files.select { |path| path.end_with?(".rb") == ruby }) }
      end
    end

    # Most strings are in many files, so each is only normalized once.
    def names_in_all(paths)
      paths.each_with_object(Set.new) { |path, strings| strings.merge(strings_in(path)) }.to_set { |string| normalize(string) }
    end

    def files
      @files ||= directories.flat_map { |directory| files_in(directory) }.uniq
    end

    def directories
      root = config.project_root
      [root, "#{root}/vendor/assets", *config.scan_dirs.map { |dir| File.expand_path(dir, root) }].select { |path| File.directory?(path) }
    end

    def files_in(directory)
      Dir.children(directory).flat_map do |name|
        path = "#{directory}/#{name}"
        next [path] if name.match?(FILE_PATTERN)
        pruned?(directory, name) || File.symlink?(path) || !File.directory?(path) ? [] : files_in(path)
      end
    rescue SystemCallError
      []
    end

    def pruned?(directory, name)
      name.start_with?(".") || CodeScanner::PRUNED_DIRECTORIES.include?(name) ||
        (directory == config.project_root && CodeScanner::PRUNED_ROOT_DIRECTORIES.include?(name))
    end

    def names_in(path)
      strings_in(path).map { |string| normalize(string) }
    end

    def normalize(string)
      self.class.name_of(string.sub(%r{\A~?/?}, "").sub(%r{(?:/\**)+\z}, ""))
    end

    def strings_in(path)
      content = read(path)
      names = [DIRECTIVE_PATTERN, IMPORT_PATTERN, STRING_PATTERN].flat_map { |pattern| content.scan(pattern).flatten }
      listed = content.scan(LIST_PATTERN).flatten.flat_map(&:split) + content.scan(TAG_PATTERN).flatten.flat_map { |arguments| arguments.scan(/:(\w+)/).flatten }
      (names + listed).uniq
    rescue SystemCallError
      []
    end

    def read(path)
      File.read(path, encoding: "utf-8").scrub
    end
  end
end
