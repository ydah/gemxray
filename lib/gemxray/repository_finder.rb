# frozen_string_literal: true

module GemXray
  class RepositoryFinder
    RUBYGEMS_API = "https://rubygems.org/api/v1/gems/"
    GITHUB_URL_PATTERN = %r{github\.com[/:]([^/\s]+/[^/?#\s]+)}.freeze
    OWNER_REPO_PATTERN = %r{\A[^/\s:]+/[^/\s]+\z}.freeze
    URL_FIELDS = %w[source_code_uri homepage_uri changelog_uri bug_tracker_uri documentation_uri].freeze

    def initialize(overrides: {}, http: HttpClient.new)
      @overrides = overrides || {}
      @http = http
    end

    # A gem from another source must not be looked up on RubyGems.org, where the same name may be someone else's gem.
    def find(gem_name, published: true)
      from_overrides(gem_name) || from_local_spec(gem_name) || (from_rubygems_api(gem_name) if published)
    end

    private

    def from_overrides(gem_name)
      value = (@overrides[gem_name.to_s] || @overrides[gem_name.to_sym]).to_s
      extract_owner_repo([value]) || value[OWNER_REPO_PATTERN]
    end

    # Bundled projects have their gems installed, which saves one API request per gem.
    def from_local_spec(gem_name)
      spec = Gem::Specification.find_all_by_name(gem_name).first
      extract_owner_repo([*spec.metadata.values_at(*URL_FIELDS), spec.homepage]) if spec
    end

    def from_rubygems_api(gem_name)
      data = @http.get("#{RUBYGEMS_API}#{gem_name}.json").json
      extract_owner_repo(data.values_at(*URL_FIELDS)) if data
    end

    def extract_owner_repo(urls)
      urls.each do |url|
        owner_repo = url.to_s[GITHUB_URL_PATTERN, 1]
        return owner_repo.delete_suffix(".git") if owner_repo
      end
      nil
    end
  end
end
