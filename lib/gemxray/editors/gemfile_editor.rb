# frozen_string_literal: true

require "bundler"
require "open3"

module GemXray
  module Editors
    class GemfileEditor
      EditResult = Struct.new(:removed, :skipped, :dry_run, :backup_path, :preview, keyword_init: true)

      BLOCK_START = /\A\s*(?:group|platforms?|install_if|source|path|git|github)\b.*\bdo\s*(?:\|[^|]*\|)?\s*\z/.freeze

      def initialize(gemfile_path)
        @gemfile_path = File.expand_path(gemfile_path)
      end

      def apply(results, dry_run:, comment:, backup: true)
        lines = File.readlines(gemfile_path, chomp: false)
        preview_hunks = []
        removed = []
        skipped = []

        results.sort_by { |result| -(result.gemfile_line || 0) }.each do |result|
          line_number = result.gemfile_line
          end_line = result.gemfile_end_line || line_number
          if !line_number || !gem_line?(lines[line_number - 1], result.gem_name)
            skipped << result.gem_name
            next
          end

          replacement =
            if comment
              ["#{leading_whitespace(lines[line_number - 1])}# Removed by gemxray: #{comment_summary(result)}\n"]
            else
              []
            end
          unless comment
            line_number, end_line = enclosing_empty_blocks(lines, line_number, end_line)
            end_line += 1 if blank_line?(lines, line_number - 1) && blank_line?(lines, end_line + 1)
          end
          original = lines[(line_number - 1)..(end_line - 1)]
          preview_hunks << build_preview_hunk(result.gem_name, line_number, original, replacement)
          lines[(line_number - 1)..(end_line - 1)] = replacement

          removed << result.gem_name
        end

        backup_path = nil
        unless dry_run || removed.empty?
          if backup
            backup_path = "#{gemfile_path}.bak"
            File.write(backup_path, File.read(gemfile_path))
          end
          File.write(gemfile_path, lines.join)
        end

        EditResult.new(
          removed: removed.reverse,
          skipped: skipped.uniq,
          dry_run: dry_run,
          backup_path: backup_path,
          preview: preview_hunks.reverse.join("\n")
        )
      end

      def bundle_install!
        # Under "bundle exec", the environment points at the bundle that runs gemxray.
        stdout, stderr, status = Bundler.with_unbundled_env do
          Open3.capture3({ "BUNDLE_GEMFILE" => gemfile_path }, "bundle", "install", chdir: project_root)
        end
        return stdout if status.success?

        raise Error, "bundle install failed: #{stderr.strip.empty? ? stdout.strip : stderr.strip}"
      end

      private

      attr_reader :gemfile_path

      def gem_line?(line, gem_name)
        line && line.match?(/^\s*gem[\s(]\s*["']#{Regexp.escape(gem_name)}["']/)
      end

      def blank_line?(lines, number)
        number.between?(1, lines.length) && lines[number - 1].strip.empty?
      end

      # Widens the range over blocks that contain nothing but the removed entry.
      def enclosing_empty_blocks(lines, first, last)
        loop do
          opener = (1...first).to_a.reverse.find { |number| !blank_line?(lines, number) }
          closer = ((last + 1)..lines.length).find { |number| !blank_line?(lines, number) }
          return [first, last] unless opener && closer
          return [first, last] unless lines[opener - 1].match?(BLOCK_START) && lines[closer - 1].strip == "end"

          first = opener
          last = closer
        end
      end

      def comment_summary(result)
        "#{result.gem_name} - #{result.reasons.map(&:detail).join(' / ')}"
      end

      def build_preview_hunk(gem_name, line_number, original_lines, replacement_lines)
        header = "@@ #{File.basename(gemfile_path)}:#{line_number}-#{line_number + original_lines.length - 1} #{gem_name} @@"
        removed = Array(original_lines).map { |line| "-#{line.chomp}" }
        added = Array(replacement_lines).map { |line| "+#{line.chomp}" }
        ([header] + removed + added).join("\n")
      end

      def leading_whitespace(line)
        line[/\A\s*/] || ""
      end

      def project_root
        File.dirname(gemfile_path)
      end
    end
  end
end
