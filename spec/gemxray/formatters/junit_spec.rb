# frozen_string_literal: true

RSpec.describe GemXray::Formatters::Junit do
  def render(*results, warnings: [])
    report = GemXray::Report.new(version: "1", ruby_version: "3.4", rails_version: nil, scanned_at: "now", results: results, warnings: warnings)
    described_class.new(gemfile_path: File.join(Dir.pwd, "Gemfile"), fails: ->(severity) { severity == :danger }).render(report)
  end

  def result(name, severity, detail, **attributes)
    reason = GemXray::Result::Reason.new(type: :unused, detail: detail, severity: severity)
    GemXray::Result.new(gem_name: name, reasons: [reason], **attributes)
  end

  it "shows findings that fail the build as failures, and others as skipped" do
    report = render(result("foo", :danger, %(needs "a" < 2 & b), gemfile_line: 3, suggestion: "Remove it"), result("bar", :info, "comes with foo", suggestion: "Keep it"))

    expect(report).to eq(<<~XML.chomp)
      <?xml version="1.0" encoding="UTF-8"?>
      <testsuites name="gemxray" tests="2" failures="1">
        <testsuite name="gemxray" tests="2" failures="1" errors="0" skipped="1">
          <testcase classname="Gemfile" name="foo (unused)">
            <failure type="danger" message="danger: needs &quot;a&quot; &lt; 2 &amp; b">Gemfile:3
      needs "a" &lt; 2 &amp; b
      Remove it</failure>
          </testcase>
          <testcase classname="Gemfile" name="bar (unused)">
            <skipped message="info: comes with foo">Gemfile
      comes with foo
      Keep it</skipped>
          </testcase>
        </testsuite>
      </testsuites>
    XML
  end

  it "has a test that passes if there are no findings, and shows warnings" do
    expect(render(warnings: ["one\e[0m & only", "two"]).lines.map(&:strip)).to include(
      '<testsuite name="gemxray" tests="1" failures="0" errors="0" skipped="0">',
      '<testcase classname="gemxray" name="No issues found"/>',
      "<system-err>one [0m &amp; only", "two</system-err>"
    )
  end
end
