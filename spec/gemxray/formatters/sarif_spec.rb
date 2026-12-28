# frozen_string_literal: true

RSpec.describe GemXray::Formatters::Sarif do
  def render(*results, warnings: [])
    report = GemXray::Report.new(version: "1", ruby_version: "3.4", rails_version: nil, scanned_at: "now", results: results, warnings: warnings)
    JSON.parse(described_class.new(gemfile_path: File.join(Dir.pwd, "my app/Gemfile")).render(report))["runs"].first
  end

  def result(name, *reasons, **attributes)
    reasons = reasons.map { |type, severity, detail| GemXray::Result::Reason.new(type: type, detail: detail, severity: severity) }
    GemXray::Result.new(gem_name: name, reasons: reasons, suggestion: "Do something", **attributes)
  end

  def fingerprints(*results)
    render(*results)["results"].map { |finding| finding.dig("partialFingerprints", "primaryLocationLineHash") }
  end

  around do |example|
    workspace = ENV.delete("GITHUB_WORKSPACE")
    example.run
  ensure
    ENV["GITHUB_WORKSPACE"] = workspace
  end

  it "reports each type of finding at the entry in the Gemfile" do
    foo = result("foo", [:unused, :danger, "not used"], [:redundant, :info, "comes with bar"], [:redundant, :info, "used"], gemfile_line: 3, gemfile_end_line: 5)
    unused, redundant = render(foo)["results"]

    expect(unused).to include("ruleId" => "unused", "level" => "error", "message" => { "text" => "foo: not used\nDo something" })
    expect(redundant).to include("ruleId" => "redundant", "level" => "note", "message" => { "text" => "foo: comes with bar\nused\nDo something" })
    expect(unused["locations"]).to eq(
      [{ "physicalLocation" => { "artifactLocation" => { "uri" => "my%20app/Gemfile" }, "region" => { "startLine" => 3, "endLine" => 5 } } }]
    )
  end

  it "uses the severity from the settings" do
    lowered = result("foo", [:unused, :danger, "not used"], [:redundant, :warning, "comes with bar"], severity: :info)

    expect(render(lowered)["results"].map { |finding| finding["level"] }).to eq(%w[note note])
  end

  it "tells apart gems without a line and treats a new vulnerability as a new finding" do
    vulnerable = ->(name, version, *ids) { result(name, *ids.map { |id| [:security_vulnerability, :danger, "#{name} #{version} is affected by #{id}"] }) }

    expect(fingerprints(vulnerable.call("a", "1.0", "CVE-1-1"), vulnerable.call("b", "1.0", "CVE-1-1")).uniq.length).to eq(2)
    expect(fingerprints(vulnerable.call("a", "1.0", "CVE-1-1"), vulnerable.call("a", "1.1", "CVE-1-1")).uniq.length).to eq(1)
    expect(fingerprints(vulnerable.call("a", "1.0", "CVE-1-1"), vulnerable.call("a", "1.0", "CVE-1-1", "GHSA-x-y")).uniq.length).to eq(2)
    expect(render(vulnerable.call("a", "1.0", "CVE-1-1")).dig("results", 0, "message", "text")).to start_with("a 1.0 is affected")
    expect(render(vulnerable.call("a", "1.0", "CVE-1-1")).dig("results", 0, "locations", 0, "physicalLocation", "region")).to eq("startLine" => 1, "endLine" => 1)
    # With another value, GitHub shows findings again that someone dismissed.
    expect(fingerprints(vulnerable.call("a", "1.0", "CVE-1-1"))).to eq(["46fa8a1de29cbb2a:1"])
  end

  it "passes on warnings about the scan" do
    invocation = render(warnings: ["incomplete"]).dig("invocations", 0)

    expect(invocation["executionSuccessful"]).to be(true)
    expect(invocation.dig("toolExecutionNotifications", 0, "message", "text")).to eq("incomplete")
  end

  it "describes the rules in the words that GitHub shows" do
    unused, vulnerability = render.dig("tool", "driver", "rules").to_h { |rule| [rule["id"], rule] }.values_at("unused", "security-vulnerability")
    help = "https://ydah.github.io/gemxray/reference/analyzers/#unused"

    expect(unused).to eq(
      "id" => "unused", "shortDescription" => { "text" => "Unused gem" }, "fullDescription" => { "text" => "Unused gem" }, "helpUri" => help,
      "help" => { "text" => "See #{help}", "markdown" => "See the [unused analyzer](#{help})." }, "properties" => { "tags" => ["maintainability"] }
    )
    expect(vulnerability.dig("properties", "tags")).to eq(["security"])
  end

  it "describes every type of finding and links to its chapter" do
    types = File.read(File.expand_path("../../../docs/reference/output.md", __dir__))[/### Reason types\n(.*?)\n## /m, 1].scan(/`(\w+)`(?=.*\|.*\|)/).flatten
    chapters = File.read(File.expand_path("../../../docs/reference/analyzers.md", __dir__)).scan(/^## (\w+)$/).flatten

    expect(types - described_class::RULES.keys.map(&:to_s)).to eq([])
    expect(described_class::RULES.values.map(&:first) - chapters).to eq([])
  end
end
