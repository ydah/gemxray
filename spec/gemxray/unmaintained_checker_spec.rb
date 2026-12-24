# frozen_string_literal: true

RSpec.describe GemXray::UnmaintainedChecker do
  let(:repository_url) { "https://api.github.com/repos/owner/repo" }
  let(:release_url) { "#{repository_url}/releases/latest" }

  def checker(http)
    described_class.new(token: nil, http: http)
  end

  it "uses the newer of the last push and the last release" do
    http = FakeHttp.new(repository_url => { "pushed_at" => "2023-01-01T00:00:00Z" },
                        release_url => { "published_at" => "2024-01-01T00:00:00Z" })

    result = checker(http).check("owner/repo")

    expect(result.last_activity_at).to eq(Time.parse("2024-01-01T00:00:00Z"))
    expect(result.error).to be_nil
  end

  it "relies on pushes when the repository has no releases" do
    http = FakeHttp.new(repository_url => { "pushed_at" => "2023-01-01T00:00:00Z" })

    result = checker(http).check("owner/repo")

    expect(result.last_activity_at).to eq(Time.parse("2023-01-01T00:00:00Z"))
    expect(result.error).to be_nil
  end

  it "skips the release lookup when a push already proves activity" do
    http = FakeHttp.new(repository_url => { "pushed_at" => "2023-01-01T00:00:00Z" })

    result = checker(http).check("owner/repo", threshold: Time.parse("2022-01-01T00:00:00Z"))

    expect(result.unmaintained?(Time.parse("2022-01-01T00:00:00Z"))).to be false
    expect(http.requests).to eq([repository_url])
  end

  it "reports lookup errors instead of guessing" do
    expect(checker(FakeHttp.new).check("owner/repo").error).to eq("repository not found")

    limited = FakeHttp.new(repository_url => { "pushed_at" => "2020-01-01T00:00:00Z" }, release_url => [403, ""])
    expect(checker(limited).check("owner/repo").error).to eq("rate limit exceeded")
  end

  it "does not ask GitHub for releases when the last release is known" do
    http = FakeHttp.new("https://api.github.com/repos/owner/repo" => { "pushed_at" => "2020-01-01T00:00:00Z" })

    result = described_class.new(token: nil, http: http).check("owner/repo", threshold: Time.utc(2024), released_at: Time.utc(2021, 2, 3))

    expect(result).to have_attributes(error: nil, last_activity_at: Time.utc(2021, 2, 3))
    expect(http.requests.length).to eq(1)
  end
end
