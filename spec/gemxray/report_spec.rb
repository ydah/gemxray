# frozen_string_literal: true

RSpec.describe GemXray::Report do
  def build_result(gem_name:, severity:)
    GemXray::Result.new(
      gem_name: gem_name,
      severity: severity,
      reasons: [GemXray::Result::Reason.new(type: :unused, detail: "test", severity: severity)]
    )
  end

  let(:results) do
    [
      build_result(gem_name: "foo", severity: :danger),
      build_result(gem_name: "bar", severity: :warning),
      build_result(gem_name: "baz", severity: :warning),
      build_result(gem_name: "qux", severity: :info)
    ]
  end

  let(:report) do
    described_class.new(
      version: "0.1.0",
      ruby_version: "3.2.2",
      rails_version: "7.1.3",
      scanned_at: "2026-01-01T00:00:00+00:00",
      results: results
    )
  end

  describe "#held_back_by" do
    it "names what the Gemfile has to change for the other fixes" do
      advice = {
        "actionpack" => "Update actionpack to 8.0.5; it also needs loofah ~> 2.25, >= 2.25.3, which needs nokogiri >= 1.19.5, but the Gemfile requires ~> 1.13.0; " \
                        "what requires an older version has to change too: the entry of rails in the Gemfile (~> 6.1.3)",
        "puma" => "Update puma to 7.2.4; what requires an older version has to change too: the Gemfile (~> 5.0)",
        "sidekiq" => "Update sidekiq to 6.5.10; it also needs redis >= 4.5.0, < 5, but 6.1.1 is locked, so limit redis in the Gemfile, too",
        "store" => "Update store to 2.0: bundle update --conservative store",
        "deep" => "Update deep to 2.0; what requires an older version has to change too: parent (< 2)"
      }
      report = lambda do |names, type = :security_vulnerability|
        results = names.map do |name|
          GemXray::Result.new(gem_name: name, suggestion: advice.fetch(name), reasons: [GemXray::Result::Reason.new(type: type, detail: "x", severity: :danger)])
        end
        described_class.new(version: "1", ruby_version: "3.4", rails_version: nil, scanned_at: "", results: results)
      end

      expect(report.call(advice.keys).held_back_by).to eq(%w[nokogiri puma rails redis])
      line = "To fix the vulnerabilities that need a change to the Gemfile, start with the versions of: nokogiri, puma, rails, redis"
      expect(GemXray::Formatters::Terminal.new.render(report.call(advice.keys)).lines.last).to eq(line)
      expect(GemXray::Formatters::Markdown.new.render(report.call(advice.keys)).lines.last).to eq("#{line}\n")
      expect(report.call(%w[puma store deep]).held_back_by).to be_empty
      expect(report.call(advice.keys, :upgrade_blocked).held_back_by).to be_empty
    end
  end

  describe "#summary" do
    it "counts results by severity" do
      summary = report.summary

      expect(summary[:total]).to eq(4)
      expect(summary[:danger]).to eq(1)
      expect(summary[:warning]).to eq(2)
      expect(summary[:info]).to eq(1)
    end

    it "returns all zeros for empty results" do
      empty_report = described_class.new(
        version: "0.1.0",
        ruby_version: "3.2.2",
        rails_version: nil,
        scanned_at: "2026-01-01T00:00:00+00:00",
        results: []
      )

      expect(empty_report.summary).to eq({ total: 0, danger: 0, warning: 0, info: 0 })
    end
  end

  describe "#to_h" do
    it "returns a complete hash representation" do
      hash = report.to_h

      expect(hash[:version]).to eq("0.1.0")
      expect(hash[:ruby_version]).to eq("3.2.2")
      expect(hash[:rails_version]).to eq("7.1.3")
      expect(hash[:scanned_at]).to eq("2026-01-01T00:00:00+00:00")
      expect(hash[:results]).to be_an(Array)
      expect(hash[:results].length).to eq(4)
      expect(hash[:summary]).to eq({ total: 4, danger: 1, warning: 2, info: 1 })
    end

    it "serializes each result via its to_h" do
      hash = report.to_h
      first = hash[:results].first

      expect(first).to have_key(:gem_name)
      expect(first).to have_key(:severity)
      expect(first).to have_key(:reasons)
    end
  end

  describe "attribute readers" do
    it "exposes version, ruby_version, rails_version, scanned_at, results" do
      expect(report.version).to eq("0.1.0")
      expect(report.ruby_version).to eq("3.2.2")
      expect(report.rails_version).to eq("7.1.3")
      expect(report.scanned_at).to eq("2026-01-01T00:00:00+00:00")
      expect(report.results.length).to eq(4)
    end
  end
end
