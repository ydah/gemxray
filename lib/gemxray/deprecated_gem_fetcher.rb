# frozen_string_literal: true

module GemXray
  class DeprecatedGemFetcher
    COMPACT_INDEX = "https://index.rubygems.org/info/"
    DEPRECATED_PATTERN = /deprecated/i
    NO_LONGER = /no longer (?:being |actively )*(?:maintained|supported|developed|updated|updating)/.freeze
    # The words also appear in READMEs of healthy gems, so where they appear matters: in the first line, in a sentence
    # about the project itself, or as a heading near the top.
    FIRST_LINE_NOTICE = /\b(?:deprecated|deprecation (?:notice|warning)|discontinued|unmaintained|end[- ]of[- ]life|#{NO_LONGER})\b/i.freeze
    END_OF_PROJECT = /
      (?:is|has\ been|should\ be\ considered)\ (?:now\ |officially\ |currently\ )?
      (?:deprecated|discontinued|unmaintained|abandoned|archived|obsolete|retired|#{NO_LONGER}|not\ (?:being\ |actively\ )*maintained)\b
    /xi.freeze
    SENTENCE_NOTICE = %r{\bthis (?:ruby )?(?:gem|project|repository|repo|library|package)(?:/\w+)? #{END_OF_PROJECT}}i.freeze
    HEADING_NOTICE = /
      ^[\#=]+[^\w\n]*(?:deprecation\ (?:notice|warning)|discontinued|unmaintained|end[-\ ]of[-\ ]life)(?:[^\w\n]*$|\s+[-–—]\s)
    /xi.freeze
    README_TOP = 2_000
    MAX_NOTICE_LENGTH = 150
    README_FILES = %w[README.md README.markdown README.rdoc README.txt README].freeze

    GemDeprecationInfo = Struct.new(
      :name,
      :version,
      :yanked,
      :post_install_message,
      :readme_notice,
      :readme_url,
      :source,
      keyword_init: true
    ) do
      def deprecated?
        yanked || post_install_deprecated? || !readme_notice.nil?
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
        source: :rubygems
      )
    end

    private

    attr_reader :check_readme, :http, :repository_finder

    # The compact index lists every version that can be installed, so a missing one has been yanked.
    def yanked?(gem_name, version)
      body = http.get("#{COMPACT_INDEX}#{gem_name}").then { |response| response.body if response.success? }
      return false unless body

      available = body.each_line.map { |line| line[/\A[^\s-]+/] }.compact
      available.any? && !available.include?(version.to_s)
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
      return plain_text(first_line) if first_line&.match?(FIRST_LINE_NOTICE)

      position = readme.index(SENTENCE_NOTICE) || readme[0, README_TOP].index(named_notice(gem_name)) ||
                 readme[0, README_TOP].index(HEADING_NOTICE)
      position && plain_text(readme.lines[readme[0, position].count("\n")])
    end

    # The name has to start a sentence, because "support for NAME is deprecated" is about something else.
    def named_notice(gem_name)
      name = gem_name.split(/[-_]/).map { |word| Regexp.escape(word) }.join("[-_ ]?")
      /(?:^|[.:!] )[^\w\n]*(?:the )?[^\w\n]*\b#{name}\b[^\w\n]*(?:(?:gem|project|library) )?#{END_OF_PROJECT}/i
    end

    def plain_text(markdown)
      text = markdown.gsub(/!?\[([^\]]*)\](?:\([^)]*\)|\[[^\]]*\])?/, '\1').gsub(%r{</?[a-z]\w*(?:\s[^>]*)?/?>}i, "").delete("*`").sub(/\A[^\p{L}\p{N}]+/, "").strip
      text.length > MAX_NOTICE_LENGTH ? "#{text[0, MAX_NOTICE_LENGTH]}..." : text
    end
  end
end
