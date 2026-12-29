# frozen_string_literal: true

require "ripper"

module GemXray
  class GemfileSourceParser
    # +groups+ and +platforms+ are those of the blocks around the entry. +conditional+ tells that one of the blocks has a condition.
    # +evaluated+ is false when only the name and the lines are known, as for a version in a variable or a false condition.
    Metadata = Struct.new(
      :name,
      :version,
      :groups,
      :platforms,
      :conditional,
      :options,
      :line_number,
      :end_line,
      :source_line,
      :statement,
      :evaluated,
      keyword_init: true
    ) do
      # As in: gem "rack", ENV["RACK_VERSION"]
      def computed_version?
        statement.to_s.match?(COMPUTED_VERSION_PATTERN)
      end
    end
    # The argument after the name is neither a plain string nor an option.
    COMPUTED_VERSION_PATTERN = /\A\s*gem[\s(]\s*["'][\w.-]+["']\s*,\s*(?:#.*\n\s*)*(?:"[^"\n]*\#\{|(?!["':#\s]|\w+:(?!:)|\w+\s*=>))/.freeze
    # Not "gem 'a' + suffix".
    NAME_PATTERN = /\A\s*gem[\s(]\s*["']([\w.-]+)["']\s*(?=[,)#]|(?:if|unless)\b|\z)/.freeze

    LIMITING_BLOCK_PATTERN = /\A(group|platform)s?[\s(]+(.+?)(?:\bdo\b|\{)\s*(?:\|.*\|)?\z/.freeze
    LIMITING_BLOCK_START = /\A\s*(?:group|platforms?)[\s(]/.freeze
    BRACE_START = /\{\s*(?:\|.*\|)?\z/.freeze
    LIMITING_BLOCK_NAMES_END = /(?:\bdo\b|\{)\s*(?:\|.*\|)?\z/.freeze
    MAX_LINES_OF_NAMES = 20
    CONDITION_PATTERN = /\A(?:install_if|if|unless|case)\b/.freeze

    # Whoever removes these lines must not remove anything else, as in "gem 'a', version; gem 'b'".
    def self.single_gem?(statement)
      Ripper.sexp(statement)&.at(1)&.length == 1 && Ripper.lex(statement).one? { |token| token[1..2] == [:on_ident, "gem"] }
    end

    def initialize(gemfile_path, source: nil)
      @gemfile_path = gemfile_path
      @source = source
    end

    def parse
      lines = without_comment_blocks((@source || File.read(gemfile_path, encoding: "utf-8")).scrub.delete_prefix("\uFEFF")).lines
      ends_of_literals = ends_of_literals_in(lines.join)
      blocks = []
      entries = []
      index = 0

      while index < lines.length
        if ends_of_literals.key?(index + 1)
          rest = lines[index].byteslice(ends_of_literals.fetch(index + 1)..)
          track_block(without_comment(rest), blocks)
          next index += 1
        end

        statement = statement_at(lines, index)
        if gem_statement_start?(statement.first)
          entries << parse_statement(statement.join, index + 1, blocks)
        else
          track_block(statement.map { |line| without_comment(line) }.join(" "), blocks)
        end
        index += statement.length
      end

      entries.compact
    end

    private

    attr_reader :gemfile_path

    # The other lines keep their numbers.
    def without_comment_blocks(source)
      source.gsub(/^=begin\b.*?^=end\b/m) { |comment| "\n" * comment.count("\n") }.sub(/^__END__\r?\n.*/m, "")
    end

    # Maps the lines that start within a string, a heredoc, or a list such as "%w[" to the column where that ends.
    # An "end" there closes no block, but the "do" of "].each do |name|" opens one.
    # In invalid code, such as a merge conflict, a single quote would hide all lines after it.
    def ends_of_literals_in(source)
      tokens = CodeScanner.tokens_in(source)
      return {} if tokens.empty? || Ripper.sexp(source).nil?

      tokens.each_with_object({}) do |((line, column), type, text), ends|
        if %i[on_tstring_content on_words_sep on_ignored_sp].include?(type)
          ends[line] = -1 if column.zero?
          text.chomp.count("\n").times { |offset| ends[line + offset + 1] = -1 }
        elsif ends[line] == -1
          ends[line] = column
        end
      end
    end

    def without_comment(line)
      line.sub(/\s#(?!\{).*/, "").strip
    end

    # The lines of the gem declaration or of the start of the block here, or just this line.
    def statement_at(lines, index)
      return block_start_at(lines, index) if lines[index].match?(LIMITING_BLOCK_START)
      return [lines[index]] unless gem_statement_start?(lines[index])

      # A quote that is not closed must not hide the gems after it.
      length = (1..(lines.length - index)).find { |count| syntax_complete?(lines[index, count].join) } || 1
      lines[index, length]
    end

    # The names of a group can continue on the next lines.
    def block_start_at(lines, index)
      names = lines[index, MAX_LINES_OF_NAMES].take_while.with_index { |line, offset| offset.zero? || !line.match?(/\A\s*(?:gem|end|source|#{LIMITING_BLOCK_START})\b/) }
      last = names.index { |line| without_comment(line).match?(LIMITING_BLOCK_NAMES_END) }
      lines[index, last ? last + 1 : 1]
    end

    # Each block has what it limits, the names, and what ends it.
    def track_block(line, blocks)
      if line.match?(/\Aend\b/)
        # Whatever a brace opened within the block is closed as well.
        blocks.pop while blocks.last&.values_at(0, 2) == [nil, "}"]
        close_block(blocks, "end")
      elsif closes_brace?(line)
        close_block(blocks, "}")
      elsif !line.end_with?(" end") # Otherwise, the whole block is on this line.
        kind, names = limit_of_block(line)
        blocks << [kind, names, line.match?(BRACE_START) ? "}" : "end"] if names
      end
    end

    def close_block(blocks, ending)
      blocks.pop if blocks.last&.last == ending
    end

    # No names mean that no block starts here.
    def limit_of_block(line)
      return ["condition", []] if line.match?(CONDITION_PATTERN)
      return unless block_start?(line)

      kind, names = line.match(LIMITING_BLOCK_PATTERN)&.captures
      [kind, parse_names(names.to_s)]
    end

    def closes_brace?(line)
      code = line.gsub(/"[^"]*"|'[^']*'/, "")
      code.count("}") > code.count("{")
    end

    def gem_statement_start?(line)
      line.match?(/\A\s*gem(?:\s|\()/) && !block_start?(without_comment(line))
    end

    def syntax_complete?(statement)
      !Ripper.sexp("begin\n#{statement}\nend\n").nil?
    end

    def parse_statement(statement, start_line, blocks)
      return unless self.class.single_gem?(statement)

      invocation = evaluate(statement, start_line)
      name = invocation ? invocation.fetch(:name) : statement[NAME_PATTERN, 1]
      return unless name

      Metadata.new(
        name: name,
        version: invocation&.fetch(:version),
        groups: names_in(blocks, "group"),
        platforms: names_in(blocks, "platform"),
        conditional: blocks.any? { |kind, *| kind == "condition" },
        options: invocation ? invocation.fetch(:options) : {},
        line_number: start_line,
        end_line: start_line + statement.lines.size - 1,
        source_line: statement.lines.first&.chomp,
        statement: statement,
        evaluated: !invocation.nil?
      )
    end

    def evaluate(statement, start_line)
      recorder = GemInvocationRecorder.new
      recorder.instance_eval(statement, gemfile_path, start_line)
      recorder.invocation
    rescue StandardError, SyntaxError
      nil
    end

    class GemInvocationRecorder
      attr_reader :invocation

      def gem(name, *args)
        options = args.last.is_a?(Hash) ? args.pop.dup : {}
        versions = args.flatten.grep(String).concat(args.grep(Gem::Requirement).map(&:to_s))
        @invocation = {
          name: name.to_s,
          version: versions.empty? ? nil : versions.join(", "),
          options: symbolize_keys(options)
        }
      end

      private

      def symbolize_keys(hash)
        hash.each_with_object({}) do |(key, value), result|
          result[key.to_sym] = value
        end
      end
    end

    def block_start?(line)
      !line.start_with?("#") && line.match?(/\bdo\b\s*(\|.*\|)?\s*\z|\A(?:begin|while|until|for|def(?!\s+[\w?!]+(?:\(.*\))?\s*=))\b|=\s*(?:if|unless|case|begin)\b|#{BRACE_START}/)
    end

    # ":test, 'my-group', optional: true" or "*%i[jruby windows]"
    def parse_names(arguments)
      arguments.gsub(/\b\w+:\s*\S+|%[wi]/, "").scan(/[\w-]+/).map(&:to_sym)
    end

    def names_in(blocks, kind)
      blocks.select { |block_kind, *| block_kind == kind }.flat_map { |_kind, names| names }.uniq
    end
  end
end
