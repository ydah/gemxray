# frozen_string_literal: true

require "fileutils"

module GemXray
  # Keeps ~/.gemxray/cache from growing forever, because the code of a gem is only useful until the gem is updated.
  module Cache
    DIRECTORIES = %w[http licenses gem_metadata/extracted gem_metadata/github gem_metadata/profiles].freeze
    MAX_AGE = 30 * 86_400
    INTERVAL = 86_400
    STAMP = "cleaned_at"

    module_function

    # Marks an entry as used, so that it is neither removed now nor while it is being read.
    def used(path)
      File.utime(nil, nil, path)
    rescue SystemCallError
      nil
    end

    def clean(directory: File.join(Dir.home, ".gemxray", "cache"), now: Time.now)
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
