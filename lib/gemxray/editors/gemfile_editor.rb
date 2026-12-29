# frozen_string_literal: true

require "bundler"
require "fileutils"
require "open3"
require "ripper"

module GemXray
  module Editors
    class GemfileEditor
      EditResult = Struct.new(:removed, :skipped, :dry_run, :edited_paths, :preview, keyword_init: true)

      BLOCK_START = /\A\s*(?:(?:group|platforms?|install_if|source|path|git|github)\b.*\bdo\s*(?:\|[^|]*\|)?\s*(?:#.*)?|(?:if|unless)\b(?!.*(?:;|\b(?:then|end)\b)).*)\s*\z/.freeze
      # Without its entries, "else" can go, whereas an empty "if" before it still matters.
      LAST_BRANCH = /\A\s*(?:else\s*(?:#.*)?|elsif\b(?!.*(?:;|\bthen\b)).*)\s*\z/.freeze
      # As in: group(:test) { gem "webmock" }
      BLOCK_IN_LINE = /\A\s*(?:group|platforms?|install_if|source)\b[^{}\n]*\{(.*)\}\s*(?:#[^{}]*)?\z/.freeze
      BLOCK_END = /\A\s*end\s*(?:#.*)?\s*\z/.freeze
      # Leaves out disabled code and comments that tools read.
      DESCRIPTION_LINE = /\A\s*#(?!\s*(?:gem[\s(]*["']|(?:group|source|platforms?)\b.*\bdo\b|end\s*$|rubocop:|frozen_string_literal:))/.freeze

      def initialize(gemfile_path)
        @gemfile_path = File.expand_path(gemfile_path)
      end

      # Leaves out the entries that cannot be removed safely, unless that applies to all of them.
      def apply(results, **options)
        edit(results, **options)
      rescue Error
        safe, unsafe = results.partition { |result| safe?(result, **options) }
        raise if safe.empty? || unsafe.empty?

        edit(safe, **options).tap { |outcome| outcome.skipped.concat(unsafe.map(&:gem_name)) }
      end

      # Not when an entry shares its lines with other code, or is in a file that other projects may use as well.
      def removable?(result)
        declared_everywhere?(result, Hash.new { |contents, path| contents[path] = File.readlines(path, encoding: "utf-8") })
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

      def parser
        @parser ||= GemfileParser.new(gemfile_path)
      end

      # An entry is either removed everywhere it is declared or left alone. Bytes that are not UTF-8 stay as they are.
      def edit(results, dry_run:, comment:, backup: true)
        # In text mode, Windows would change the line endings of the whole file.
        files = Hash.new { |contents, path| contents[path] = File.readlines(path, mode: "rb", encoding: "utf-8") }
        removable, skipped = results.partition { |result| declared_everywhere?(result, files) }

        edits = removable.flat_map { |result| result.locations.map { |location| [result, location] } }
        hunks = edits.sort_by { |_result, location| [path_of(location), -location.line] }.map do |result, location|
          remove_entry(path_of(location), files[path_of(location)], result, location, comment: comment)
        end
        edited = files.slice(*edits.map { |_result, location| path_of(location) })
        check(edited, removable.map(&:gem_name))
        edited.each { |path, lines| write(path, lines, backup: backup) } unless dry_run

        EditResult.new(
          removed: removable.sort_by(&:gemfile_line).map(&:gem_name),
          skipped: skipped.map(&:gem_name).uniq,
          dry_run: dry_run,
          edited_paths: edited.keys,
          preview: hunks.reverse.join("\n")
        )
      end

      def declared_everywhere?(result, files)
        result.locations.any? && result.locations.all? do |location|
          parser.editable?(path_of(location)) && declares?(files[path_of(location)][(location.line - 1)..(location.end_line - 1)], result.gem_name)
        end
      end

      def check(edited, removed)
        edited.each { |path, lines| check_syntax(path, lines) }
        check_other_gems(edited.transform_values(&:join), removed) if removed.any?
      end

      def safe?(result, **options)
        edit([result], **options, dry_run: true)
        true
      rescue Error
        false
      end

      def path_of(location)
        location.path || gemfile_path
      end

      def remove_entry(path, lines, result, location, comment:)
        first = location.line
        last = location.end_line
        replacement = []
        if comment
          line_ending = lines[last - 1].scrub[/\r?\n\z/]
          replacement = ["#{leading_whitespace(lines[first - 1])}# Removed by gemxray: #{comment_summary(result)}#{line_ending}"]
        else
          first = description_start(lines, first, last)
          first, last = enclosing_empty_blocks(lines, first, last)
          last += 1 if blank_line?(lines, first - 1) && blank_line?(lines, last + 1)
        end

        original = lines[(first - 1)..(last - 1)]
        lines[(first - 1)..(last - 1)] = replacement
        build_preview_hunk(path, result.gem_name, first, original, replacement)
      end

      # For example, "gem" can be the second line of a longer expression.
      def check_syntax(path, lines)
        return if Ripper.sexp(lines.join) || Ripper.sexp(File.read(path, encoding: "utf-8")).nil?

        raise Error, "#{path} was not changed, because it would no longer be valid Ruby; remove the gems by hand"
      end

      # For example, "gem 'a', (version = '1')" also sets a variable for the next lines.
      def check_other_gems(edited, removed)
        before, after = [{}, edited].map { |contents| parser.declarations(contents) }
        left = removed.select { |name| after&.key?(name) || edited.each_value.any? { |source| mentions?(source, name) } }
        raise Error, "#{edited.keys.join(' and ')} was not changed, because another entry for #{left.join(', ')} would stay; remove the gems by hand" if left.any?

        before, after = [before, after].map { |declarations| declarations&.except(*removed) }
        return if before.nil? || before == after

        affected = ": #{before.keys.reject { |name| before[name] == after[name] }.join(', ')}" if after
        raise Error, "#{edited.keys.join(' and ')} was not changed, because that would affect other gems#{affected}; remove the gems by hand"
      end

      # Bundler does not see an entry whose condition does not hold here, as in: if ENV["CI"] then gem "simplecov" end
      def mentions?(source, gem_name)
        tokens = CodeScanner.tokens_in(source.scrub).reject { |token| %i[on_sp on_lparen].include?(token[1]) }
        tokens.each_cons(3).any? { |call, _quote, name| call[1..2] == [:on_ident, "gem"] && name[1..2] == [:on_tstring_content, gem_name] }
      end

      def write(path, lines, backup:)
        FileUtils.cp(path, "#{path}.bak") if backup
        File.binwrite(path, lines.join)
      end

      # The name can be on the line after "gem(".
      def declares?(lines, gem_name)
        source = lines.to_a.join.scrub.delete_prefix("\uFEFF")
        source = source[BLOCK_IN_LINE, 1] || source
        source.match?(/\A\s*gem[\s(]\s*["']#{Regexp.escape(gem_name)}["']/) && GemfileSourceParser.single_gem?(source)
      end

      def blank_line?(lines, number)
        number.between?(1, lines.length) && lines[number - 1].scrub.strip.empty?
      end

      # A comment describes the entries up to the next blank line, so it goes when the last of them does.
      def description_start(lines, first, last)
        return first unless last == lines.length || blank_line?(lines, last + 1) || lines[last].scrub.match?(BLOCK_END)

        first -= 1 while first > 1 && lines[first - 2].scrub.match?(DESCRIPTION_LINE)
        first
      end

      # Widens the range over blocks that contain nothing but the removed entry.
      def enclosing_empty_blocks(lines, first, last)
        loop do
          opener = (1...first).to_a.reverse.find { |number| !blank_line?(lines, number) }
          closer = ((last + 1)..lines.length).find { |number| !blank_line?(lines, number) }
          return [first, last] unless opener && closer
          return [first, last] unless lines[closer - 1].scrub.match?(BLOCK_END)
          return [opener, closer - 1] if lines[opener - 1].scrub.match?(LAST_BRANCH)
          return [first, last] unless lines[opener - 1].scrub.match?(BLOCK_START)

          first = opener
          last = closer
        end
      end

      def comment_summary(result)
        "#{result.gem_name} - #{result.reasons.map(&:detail).join(' / ')}"
      end

      def build_preview_hunk(path, gem_name, line_number, original_lines, replacement_lines)
        header = "@@ #{path.delete_prefix("#{project_root}/")}:#{line_number}-#{line_number + original_lines.length - 1} #{gem_name} @@"
        removed = Array(original_lines).map { |line| "-#{line.chomp}" }
        added = Array(replacement_lines).map { |line| "+#{line.chomp}" }
        GemXray.without_passwords(([header] + removed + added).join("\n"))
      end

      def leading_whitespace(line)
        line.scrub[/\A\s*/] || ""
      end

      def project_root
        File.dirname(gemfile_path)
      end
    end
  end
end
