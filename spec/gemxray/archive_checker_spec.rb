# frozen_string_literal: true

RSpec.describe GemXray::ArchiveChecker do
  def check(response)
    http = FakeHttp.new("https://api.github.com/repos/owner/repo" => response)
    described_class.new(token: nil, http: http).check("owner/repo")
  end

  it "reads the archived flag" do
    expect(check({ "archived" => true }).archived).to be true
    expect(check({ "archived" => false }).archived).to be false
  end

  it "leaves the status unknown when the repository cannot be read" do
    expect(check([404, ""])).to have_attributes(archived: nil, error: "repository not found")
    expect(check([403, ""])).to have_attributes(archived: nil, error: "rate limit exceeded")
  end
end
