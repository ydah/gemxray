# frozen_string_literal: true

RSpec.describe GemXray::Formatters::Markdown do
  it "lists every finding, with text from elsewhere kept out of the markup" do
    reason = GemXray::Result::Reason.new(type: :unused, detail: "a | b\n<img src=x> [link](https://example.com), thanks to @someone", severity: :danger)
    results = [GemXray::Result.new(gem_name: "foo", gemfile_line: 3, reasons: [reason], suggestion: "Remove it")]
    report = GemXray::Report.new(version: "1", ruby_version: "3.4", rails_version: nil, scanned_at: "now", results: results,
                                 warnings: ["incomplete"])

    expect(described_class.new.render(report)).to eq(<<~'MARKDOWN'.sub("@", "@\u200B"))
      ## gemxray

      | Severity | Gem | Line | Finding |
      | --- | --- | --- | --- |
      | danger | foo (unused) | Gemfile:3 | a \| b \<img src=x> \[link\](https://example.com), thanks to @someone<br>Remove it |

      > Warning: incomplete
    MARKDOWN
  end

  it "ends with one command for all gems that can be updated right away" do
    results = %w[rack rexml].map do |name|
      GemXray::Result.new(gem_name: name, reasons: [], suggestion: "Update: bundle update --conservative #{name}")
    end
    report = GemXray::Report.new(version: "1", ruby_version: "3.4", rails_version: nil, scanned_at: "now", results: results)

    expect(described_class.new.render(report)).to end_with("\n\n```\nbundle update --conservative rack rexml\n```\n")
  end

  it "says so when there is nothing to report" do
    report = GemXray::Report.new(version: "1", ruby_version: "3.4", rails_version: nil, scanned_at: "now", results: [])

    expect(described_class.new.render(report)).to eq("## gemxray\n\nNo issues found.\n")
  end
end
