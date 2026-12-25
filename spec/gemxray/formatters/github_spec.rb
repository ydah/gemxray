# frozen_string_literal: true

RSpec.describe GemXray::Formatters::Github do
  def render(*results)
    report = GemXray::Report.new(version: "1", ruby_version: "3.4", rails_version: nil, scanned_at: "now", results: results)
    described_class.new(gemfile_path: File.join(Dir.pwd, "apps/web/Gemfile")).render(report)
  end

  def result(severity:, detail:, **attributes)
    reason = GemXray::Result::Reason.new(type: :unused, detail: detail, severity: severity)
    GemXray::Result.new(gem_name: "foo", reasons: [reason], suggestion: "Remove it", **attributes)
  end

  around do |example|
    workspace = ENV.delete("GITHUB_WORKSPACE")
    example.run
  ensure
    ENV["GITHUB_WORKSPACE"] = workspace
  end

  it "points annotations at the Gemfile lines" do
    expect(render(result(severity: :danger, detail: "not used", gemfile_line: 3, gemfile_end_line: 5)))
      .to eq("::error file=apps/web/Gemfile,line=3,endLine=5,title=foo (unused)::not used%0ARemove it")
  end

  it "maps severities and leaves out unknown lines" do
    expect(render(result(severity: :warning, detail: "x"))).to start_with("::warning file=apps/web/Gemfile,title=")
    expect(render(result(severity: :info, detail: "x"))).to start_with("::notice ")
  end

  it "escapes text that would break the workflow command" do
    expect(render(result(severity: :info, detail: "100%\n::error::injected"))).to end_with(
      "::100%25%0A::error::injected%0ARemove it"
    )
  end

  it "lists every finding in the job summary, with text from elsewhere kept out of the markup" do
    results = [result(severity: :danger, detail: "a | b\n<img src=x> [link](https://example.com)", gemfile_line: 3)]
    report = GemXray::Report.new(version: "1", ruby_version: "3.4", rails_version: nil, scanned_at: "now", results: results,
                                 warnings: ["incomplete"])
    formatter = described_class.new(gemfile_path: "Gemfile")

    expect(formatter.summary(report)).to eq(<<~'MARKDOWN')
      ## gemxray

      | Severity | Gem | Line | Finding |
      | --- | --- | --- | --- |
      | danger | foo (unused) | Gemfile:3 | a \| b \<img src=x> \[link\](https://example.com)<br>Remove it |

      > Warning: incomplete
    MARKDOWN
  end

  it "ends the job summary with one command for all gems that can be updated right away" do
    results = %w[rack rexml].map do |name|
      GemXray::Result.new(gem_name: name, reasons: [], suggestion: "Update: bundle update --conservative #{name}")
    end
    report = GemXray::Report.new(version: "1", ruby_version: "3.4", rails_version: nil, scanned_at: "now", results: results)

    expect(described_class.new(gemfile_path: "Gemfile").summary(report)).to end_with("\n\n```\nbundle update --conservative rack rexml\n```\n")
  end

  it "says so when there is nothing to report" do
    expect(render).to eq("No issues found.")
  end

  it "shows warnings about the run first" do
    report = GemXray::Report.new(version: "1", ruby_version: "3.4", rails_version: nil, scanned_at: "now", results: [],
                                 warnings: ["100% offline"])

    expect(described_class.new(gemfile_path: "Gemfile").render(report))
      .to eq("::warning title=gemxray::100%25 offline\nNo issues found.")
  end
end
