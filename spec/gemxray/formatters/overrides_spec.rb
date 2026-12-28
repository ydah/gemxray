# frozen_string_literal: true

RSpec.describe GemXray::Formatters::Overrides do
  def result(gem_name, *types)
    reasons = types.map { |type| GemXray::Result::Reason.new(type: type, detail: "detail", severity: :warning) }
    GemXray::Result.new(gem_name: gem_name, reasons: reasons, suggestion: ("Update it" if types.include?(:security_vulnerability)))
  end

  def render(results, existing: {})
    report = GemXray::Report.new(version: "1", ruby_version: "3.4", rails_version: nil, scanned_at: "now", results: results)
    described_class.new(existing: existing).render(report)
  end

  it "ignores the analyzers that reported each gem, and keeps the existing overrides" do
    output = render([result("nokogiri", :unused, :redundant), result("rack", :license_unknown, :archived), result("json", :version_redundant)],
                    existing: { puma: { severity: "info" }, rack: { ignore: ["unused"] } })

    expect(YAML.safe_load(output)).to eq(
      "overrides" => {
        "puma" => { "severity" => "info" },
        "rack" => { "ignore" => %w[unused license archive] },
        "nokogiri" => { "ignore" => %w[unused redundant] },
        "json" => { "ignore" => ["version"] }
      }
    )
  end

  it "never ignores vulnerabilities" do
    output = render([result("rack", :security_vulnerability, :redundant), result("rexml", :security_vulnerability)])

    expect(output).to include("# rack has known vulnerabilities, which are not ignored: Update it", "# rexml has")
    expect(YAML.safe_load(output)).to eq("overrides" => { "rack" => { "ignore" => ["redundant"] } })
  end

  it "stays valid YAML without findings" do
    expect(YAML.safe_load(render([]))).to be_nil.or eq(false)
  end

  it "names analyzers that exist for every reason a scan can report" do
    source = Dir[File.expand_path("../../../lib/gemxray/analyzers/*.rb", __dir__)].map { |path| File.read(path) }.join
    types = source.scan(/type: :(\w+)/).flatten.map(&:to_sym).uniq - described_class::NEVER_IGNORED.keys
    names = types.map { |type| described_class::ANALYZERS.fetch(type, type.to_s).to_sym }

    expect(names - GemXray::Scanner::ANALYZERS.keys).to eq([])
  end
end
