# frozen_string_literal: true

module GemXray
  class DeprecatedGemFetcher
    COMPACT_INDEX = "https://index.rubygems.org/info/"
    DEPRECATED_PATTERN = /deprecated/i
    README_DEPRECATED_PATTERN = /this gem is deprecated/i
    README_FILES = %w[README.md README.markdown README.rdoc README.txt README].freeze

    GemDeprecationInfo = Struct.new(
      :name,
      :version,
      :yanked,
      :post_install_message,
      :readme_deprecated,
      :readme_url,
      :source,
      keyword_init: true
    ) do
      def deprecated?
        yanked || post_install_deprecated? || readme_deprecated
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
      readme_deprecated, readme_url = check_readme ? readme_status(gem_name) : [false, nil]
      GemDeprecationInfo.new(
        name: gem_name,
        version: version&.to_s,
        yanked: published && !version.nil? && yanked?(gem_name, version),
        post_install_message: post_install_message(gem_name, version),
        readme_deprecated: readme_deprecated,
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
      return [false, nil] unless owner_repo

      README_FILES.each do |filename|
        url = "https://raw.githubusercontent.com/#{owner_repo}/HEAD/#{filename}"
        response = http.get(url)
        return [response.body.b.match?(README_DEPRECATED_PATTERN), url] if response.success?
        break unless response.not_found?
      end

      [false, nil]
    end
  end
end
