# frozen_string_literal: true

require "yaml"

module GemXray
  class DeprecatedGemFetcher
    COMPACT_INDEX = "https://index.rubygems.org/info/"
    DEPRECATED_PATTERN = /deprecated/i
    # Not "no longer supported on Ruby 1.9", but "no longer supported in favor of".
    NO_LONGER = /
      no\ longer\ (?:being\ |actively\ )*
      (?:supported(?!\s+(?:on|for|with|in(?!\s+fav))\s)|maintained|developed|updated|updating|under\ (?:active\ )?development)
      (?!\s+(?:by\s+(?:the|its)\s+original|(?:on|for|with|in)\s+(?:\w+\s+)?(?:j?ruby|rails|versions?)\b))
    /xi.freeze
    # The words also appear in READMEs of healthy gems, so where they appear matters: in the first line, in a sentence
    # about the project itself, or as a heading near the top.
    FIRST_LINE_NOTICE = /\b(?:deprecated|deprecation (?:notice|warning)|discontinued|unmaintained|end[- ]of[- ]life|#{NO_LONGER})\b/i.freeze
    END_OF_PROJECT = /
      (?:
        (?:is|has\ been|was\ rendered|should\ be\ considered)\ (?:now\ |officially\ |currently\ |effectively\ )?
        (?:deprecated|discontinued|unmaintained|abandoned|archived|obsolete|retired|out\ of\ support|#{NO_LONGER}|
           not\ (?:being\ |actively\ )*maintained|not\ under\ active\ development|(?:superseded|replaced)\ by(?!\ an?\ )) |
        has\ been\ (?:superseded|replaced)\ by |
        isn['’]t\ (?:being\ |actively\ )*maintained |
        has\ reached\ (?:its\ )?end[-\ ]of[-\ ]life
      )\b(?!-)
    /xi.freeze
    PROJECT = /this (?:(?:ruby|rails) )?(?:gem|project|repository|repo|library|package|plugin|engine)\b/i.freeze
    SENTENCE_NOTICE = %r{
      (?<!\bif\ |\d\ of\ |\bversion\ of\ |\bbranch\ of\ )\b#{PROJECT}(?:/\w+)?\ #{END_OF_PROJECT} |
      (?<!\bif\ )\b(?:I|we)(?:['’]m|['’]re|\ am|\ are)?\ (?:no\ longer|not)\ (?:actively\ )?maintain(?:ing)?\ (?:or\ \w+\ )?#{PROJECT}
    }xi.freeze
    HEADING_WORDS = /(?:deprecation\ (?:notice|warning)|discontinued|unmaintained|no\ longer\ maintained|end[-\ ]of[-\ ]life)/i.freeze
    HEADING_NOTICE = /
      ^[\#=]+[^\w\n]*(?:(?:(?:project\ )?status|notice|warning)[^\w\n]+)?#{HEADING_WORDS}(?:[^\w\n]*$|\s+[-–—]\s) |
      ^#{HEADING_WORDS}[^\w\n]*\n[-=]{3,}\s*$
    /xi.freeze
    # In lower case, "Deprecated" is often the title of a list of old options.
    LABEL_NOTICE = /^[^\w\n]*(?:DEPRECATED(?=[^\w\n]*$|[*_]*[:.!])|[Dd]eprecated in fav)/.freeze
    # Below these headings, labels are about single options or versions.
    DETAILS_HEADING = /^\#+[^\n]*(?:change|option|config|setting|usage|release|history|\d\.\d)/i.freeze
    TITLE = /\A(?:(?!^\#|<h1\b|^={3}).)*^\#(?!\#)[^\n]*/mi.freeze
    README_TOP = 2_000
    # The rest of a paragraph often names the successor. Headings, lists, tables, and badges start something else.
    PARAGRAPH = /\A[^\n]*(?:\n(?![ \t\r>]*(?:[\#=|<*+-]|\[?!\[|```|\d+\.\s|$))[^\n]*)*/.freeze
    # These say nothing about the reason or the successor, but the paragraph below often does.
    BARE_LABEL = /\A[^\w\n]*(?:(?:(?:project )?status|notice|warning)[^\w\n]+)?(?:deprecated|#{HEADING_WORDS})[^\w\n]*\z/i.freeze
    NOT_A_PARAGRAPH = /\A(?:[\#=|<]|[*+-]\s|[-_*]{3}|\[?!\[|```|\d+\.\s|\z)/.freeze
    MAX_NOTICE_LENGTH = 150
    README_FILES = %w[README.md readme.md README.markdown README.rdoc README.txt README].freeze

    GemDeprecationInfo = Struct.new(
      :name,
      :version,
      :yanked,
      :post_install_message,
      :readme_notice,
      :readme_url,
      :successor,
      :source,
      keyword_init: true
    ) do
      def deprecated?
        yanked || post_install_deprecated? || !readme_notice.nil? || !successor.nil?
      end

      def post_install_deprecated?
        post_install_message.to_s.match?(DEPRECATED_PATTERN)
      end
    end

    def initialize(check_readme: true, http: HttpClient.new, repository_finder: RepositoryFinder.new(http: http))
      @check_readme = check_readme
      @http = http
      @repository_finder = repository_finder
    end

    # +published+ tells whether the version is expected on RubyGems.org at all.
    def fetch(gem_name, version: nil, published: true)
      readme_notice, readme_url = readme_status(gem_name) if check_readme && published
      GemDeprecationInfo.new(
        name: gem_name,
        version: version&.to_s,
        yanked: published && !version.nil? && yanked?(gem_name, version),
        post_install_message: post_install_message(gem_name, version),
        readme_notice: readme_notice,
        readme_url: readme_url,
        successor: (successors[gem_name] if published),
        source: :rubygems
      )
    end

    # The compact index lists every version that can be installed, so a missing one has been yanked.
    # It may also be newer than the index in the cache.
    def yanked?(gem_name, version)
      %i[get refresh].all? do |method|
        response = http.public_send(method, "#{COMPACT_INDEX}#{gem_name}")
        available = response.success? ? response.body.each_line.map { |line| line[/\A[^\s-]+/] }.compact : []
        available.any? && !available.include?(version.to_s)
      end
    end

    private

    attr_reader :check_readme, :http, :repository_finder

    # Many of these gems never got a notice in their README.
    def successors
      @successors ||= YAML.safe_load_file(File.join(GemXray.root, "data", "successors.yml"))
    end

    # RubyGems.org does not expose this message, so it is only known for installed gems.
    def post_install_message(gem_name, version)
      specs = Gem::Specification.find_all_by_name(gem_name)
      spec = version ? specs.find { |candidate| candidate.version.to_s == version.to_s } : specs.first
      spec&.post_install_message
    end

    def readme_status(gem_name)
      owner_repo = repository_finder.find(gem_name)
      return unless owner_repo

      README_FILES.each do |filename|
        url = "https://raw.githubusercontent.com/#{owner_repo}/HEAD/#{filename}"
        response = http.get(url)
        return [notice_in(response.body.dup.force_encoding("utf-8").scrub, gem_name), url] if response.success?
        break unless response.not_found?
      end

      nil
    end

    def notice_in(readme, gem_name)
      first_line = readme[/\S.*/]
      return notice_at(readme, readme.index(first_line)) if first_line&.match?(FIRST_LINE_NOTICE)

      position = readme.index(SENTENCE_NOTICE) || readme[0, README_TOP].index(named_notice(gem_name)) ||
                 readme[0, README_TOP].index(HEADING_NOTICE) || label_position(readme[0, README_TOP])
      notice_at(readme, position) if position
    end

    def label_position(top)
      top[0, top.index(DETAILS_HEADING, top[TITLE].to_s.length) || top.length].index(LABEL_NOTICE)
    end

    def notice_at(readme, position)
      start = readme[0, position].rindex("\n")&.succ || 0
      notice = readme[start..]
      text = notice[notice.match?(/\A[> ]*[#=]/) ? /\A.*/ : PARAGRAPH]
      below = paragraph_below(notice[text.length..]) if text.match?(BARE_LABEL)
      text = "#{text.sub(/[^\p{L}\p{N}]+\z/, '')}. #{below}" if below
      plain_text(text[0, README_TOP].gsub(/\s*\n[\s>]*/, " "))
    end

    def paragraph_below(rest)
      text = rest[0, README_TOP].sub(/\A[\s>]*(?:[-=]{3,}\s*\n[\s>]*)?/, "")
      text[PARAGRAPH] unless text.match?(NOT_A_PARAGRAPH)
    end

    # The name has to start a sentence, because "support for NAME is deprecated" is about something else.
    def named_notice(gem_name)
      name = gem_name.split(/[-_]/).map { |word| Regexp.escape(word) }.join("[-_ ]?")
      /(?:^|[.:!][*_]* )[^\w\n]*(?:the )?[^\w\n]*\b#{name}\b[^\w\n]*(?:(?:gem|project|library) )?#{END_OF_PROJECT}/i
    end

    def plain_text(markdown)
      text = markdown.gsub(/!?\[([^\]]*)\](?:\([^)]*\)|\[[^\]]*\])?/, '\1').gsub(%r{</?[a-z]\w*(?:\s[^>]*)?/?>}i, "").delete("*`").sub(/\A[^\p{L}\p{N}]+/, "").strip
      text.length > MAX_NOTICE_LENGTH ? "#{text[0, MAX_NOTICE_LENGTH]}..." : text
    end
  end
end
