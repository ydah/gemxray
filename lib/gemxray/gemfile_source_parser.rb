# frozen_string_literal: true

require "ripper"

module GemXray
  class GemfileSourceParser
    # +evaluated+ is false when only the name and the lines are known, as for a version in a variable or a false condition.
    Metadata = Struct.new(
      :name,
      :version,
      :groups,
      :options,
      :line_number,
      :end_line,
      :source_line,
      :statement,
      :evaluated,
      keyword_init: true
    )
    # Not "gem 'a' + suffix".
    NAME_PATTERN = /\A\s*gem[\s(]\s*["']([\w.-]+)["']\s*(?=[,)#]|(?:if|unless)\b|\z)/.freeze

    def initialize(gemfile_path, source: nil)
      @gemfile_path = gemfile_path
      @source = source
    end

    def parse
      lines = without_comment_blocks((@source || File.read(gemfile_path, encoding: "utf-8")).scrub).lines
      block_groups = []
      entries = []
      index = 0

      while index < lines.length
        statement = statement_at(lines, index)
        if gem_statement_start?(statement.first)
          entries << parse_statement(statement.join, index + 1, block_groups.flatten.uniq)
        else
          track_block(statement.first.strip, block_groups)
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

    # The lines of the gem declaration that starts here, or just this line.
    def statement_at(lines, index)
      return [lines[index]] unless gem_statement_start?(lines[index])

      rest = lines.length - index
      length = (1..rest).find { |count| syntax_complete?(lines[index, count].join) } || rest
      lines[index, length]
    end

    def track_block(line, block_groups)
      if line == "end"
        block_groups.pop
      elsif block_start?(line)
        block_groups << (group_block_start?(line) ? parse_group_names(line) : [])
      end
    end

    def gem_statement_start?(line)
      line.match?(/\A\s*gem(?:\s|\()/) && !block_start?(line.strip)
    end

    def syntax_complete?(statement)
      !Ripper.sexp("begin\n#{statement}\nend\n").nil?
    end

    # Whoever removes these lines must not remove anything else, as in "gem 'a', version; gem 'b'".
    def single_gem?(statement)
      Ripper.sexp(statement)&.at(1)&.length == 1 && Ripper.lex(statement).one? { |token| token[1..2] == [:on_ident, "gem"] }
    end

    def parse_statement(statement, start_line, groups)
      return unless single_gem?(statement)

      invocation = evaluate(statement, start_line)
      name = invocation ? invocation.fetch(:name) : statement[NAME_PATTERN, 1]
      return unless name

      Metadata.new(
        name: name,
        version: invocation&.fetch(:version),
        groups: groups,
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

    def group_block_start?(line)
      line.match?(/\Agroup\s+.+\s+do\s*\z/)
    end

    def block_start?(line)
      !line.start_with?("#") && line.match?(/\bdo\b\s*(\|.*\|)?\s*\z/)
    end

    def parse_group_names(line)
      line
        .sub(/\Agroup\s+/, "")
        .sub(/\s+do\s*\z/, "")
        .split(",")
        .map { |item| item.strip.delete_prefix(":").delete_prefix('"').delete_suffix('"').delete_prefix("'").delete_suffix("'").to_sym }
    end
  end
end
