# frozen_string_literal: true

require "fileutils"
require "tmpdir"

module GemXray
  # Keeps ~/.gemxray/cache from growing forever, because the code of a gem is only useful until the gem is updated.
  module Cache
    DIRECTORIES = %w[http licenses gem_metadata/extracted gem_metadata/github gem_metadata/profiles].freeze
    MAX_AGE = 30 * 86_400
    INTERVAL = 86_400
    STAMP = "cleaned_at"

    @lock = Mutex.new

    module_function

    # Containers often have no home directory that can be written to, so everything is kept for this run only.
    def directory(*names)
      File.join(writable?(home) ? home : @lock.synchronize { @temporary ||= temporary_directory }, *names)
    end

    def home
      File.join(Dir.home, ".gemxray", "cache")
    rescue ArgumentError
      File::NULL
    end

    def writable?(path)
      FileUtils.mkdir_p(path)
      File.writable?(path)
    rescue SystemCallError
      false
    end

    def temporary_directory
      owner = Process.pid
      Dir.mktmpdir("gemxray").tap { |path| at_exit { FileUtils.rm_rf(path) if Process.pid == owner } }
    rescue ArgumentError, SystemCallError
      home
    end

    # Marks an entry as used, so that it is neither removed now nor while it is being read.
    def used(path)
      # Writing to hundreds of entries takes a while, and once a day is enough.
      File.utime(nil, nil, path) if Time.now - File.mtime(path) > INTERVAL
    rescue SystemCallError
      nil
    end

    def clean(directory: home, now: Time.now)
      stamp = File.join(directory, STAMP)
      return if !File.directory?(directory) || (File.exist?(stamp) && now - File.mtime(stamp) < INTERVAL)

      FileUtils.touch(stamp)
      DIRECTORIES.each do |name|
        parent = File.join(directory, name)
        next unless File.directory?(parent)

        paths = Dir.children(parent).map { |child| File.join(parent, child) }
        FileUtils.rm_rf(paths.select { |path| now - File.lstat(path).mtime > MAX_AGE })
      end
    rescue SystemCallError
      nil
    end
  end
end
