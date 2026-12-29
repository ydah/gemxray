# frozen_string_literal: true

RSpec.describe GemXray::Formatters::Terminal do
  it "renders grouped reasons in a tree-style report" do
    report = GemXray::Report.new(
      version: GemXray::VERSION,
      ruby_version: "3.2.2",
      rails_version: "7.1.3",
      scanned_at: Time.now.iso8601,
      results: [
        GemXray::Result.new(
          gem_name: "net-imap",
          severity: :danger,
          reasons: [
            GemXray::Result::Reason.new(type: :unused, detail: "unused", severity: :danger),
            GemXray::Result::Reason.new(type: :redundant, detail: "via mail", severity: :warning)
          ]
        )
      ]
    )

    output = described_class.new.render(report)

    expect(output).to include("🧹 gemxray scan results")
    expect(output).to include("[DANGER] net-imap")
    expect(output).to include("├─ unused")
    expect(output).to include("└─ via mail")
    expect(output).to include("Total: 1 (DANGER: 1, WARNING: 0, INFO: 0)")
  end

  it "shows suggestions that go beyond removing the entry" do
    reason = GemXray::Result::Reason.new(type: :unused, detail: "unused", severity: :danger)
    results = [GemXray::Result.new(gem_name: "rack", reasons: [reason], suggestion: "Update rack to 3.0.1"),
               GemXray::Result.new(gem_name: "puma", reasons: [reason])]
    report = GemXray::Report.new(version: "1", ruby_version: "3.4", rails_version: nil, scanned_at: "now", results: results)

    expect(described_class.new.render(report).scan(/→ .*/)).to eq(["→ Update rack to 3.0.1"])
  end

  it "shows only the first of many vulnerabilities" do
    shown = lambda do |count|
      reasons = (1..count).map { |number| GemXray::Result::Reason.new(type: :security_vulnerability, detail: "CVE-#{number}", severity: :danger) }
      reasons += %i[security_vulnerability license_unknown].map { |type| GemXray::Result::Reason.new(type: type, detail: "installed through a -> rack", severity: :danger) }
      reasons << GemXray::Result::Reason.new(type: :unused, detail: "unused", severity: :warning)
      results = [GemXray::Result.new(gem_name: "rack", reasons: reasons)]
      report = GemXray::Report.new(version: "1", ruby_version: "3.4", rails_version: nil, scanned_at: "now", results: results)
      described_class.new.render(report).scan(/[├└]─ (.*)/).flatten
    end

    expect(shown.call(6)).to eq([*%w[CVE-1 CVE-2 CVE-3 CVE-4 CVE-5 CVE-6], "installed through a -> rack", "unused"])
    expect(shown.call(7)).to eq([*%w[CVE-1 CVE-2 CVE-3 CVE-4 CVE-5], "installed through a -> rack", "unused", "2 more vulnerabilities (--format json lists all of them)"])
  end

  it "ends with one command for all gems that can be updated right away" do
    reason = GemXray::Result::Reason.new(type: :security_vulnerability, detail: "x", severity: :danger)
    advice = { "rexml" => "Update: bundle update --conservative rexml; also this", "rails" => "Update rails; what requires an older version",
               "rack" => "Update: bundle update --conservative rack",
               "activerecord" => "until then, bundle update --conservative rack rails reduces the known vulnerabilities from 2 to 1" }
    last_line = lambda do |*names|
      results = names.map { |name| GemXray::Result.new(gem_name: name, reasons: [reason], suggestion: advice[name]) }
      report = GemXray::Report.new(version: "1", ruby_version: "3.4", rails_version: nil, scanned_at: "now", results: results)
      described_class.new.render(report).lines.last
    end

    expect(last_line.call("rexml", "rails", "rack")).to end_with(": bundle update --conservative rack rexml")
    expect(last_line.call("rexml", "rack", "activerecord")).to end_with(": bundle update --conservative rails && bundle update --conservative rack rexml")
    expect(last_line.call("rexml", "rails")).to start_with("Total: 2")
  end

  it "has a separate command for what can be updated before an upgrade" do
    results = { "tables" => :upgrade_blocked, "forms" => :upgrade_blocked, "rack" => :security_vulnerability, "rexml" => :security_vulnerability }.map do |name, type|
      GemXray::Result.new(gem_name: name, reasons: [GemXray::Result::Reason.new(type: type, detail: "x", severity: :warning)], suggestion: "Update it: bundle update --conservative #{name}")
    end
    report = GemXray::Report.new(version: "1", ruby_version: "3.4", rails_version: nil, scanned_at: "now", results: results)

    expect(described_class.new.render(report).lines.last(2).map(&:chomp)).to eq(
      ["To fix the vulnerabilities that need no other change: bundle update --conservative rack rexml",
       "To get ready for the upgrade with what needs no other change: bundle update --conservative forms tables"]
    )
    expect(GemXray::Formatters::Markdown.new.render(report)).to include("To get ready for the upgrade with what needs no other change:\n\n```\nbundle update --conservative forms tables\n```\n")
  end

  it "has one command for all missing gems" do
    render = lambda do |formatter, *suggestions, severity: :warning|
      results = suggestions.map { |text| GemXray::Result.new(gem_name: "x", reasons: [GemXray::Result::Reason.new(type: :missing, detail: "x", severity: severity)], suggestion: text) }
      formatter.render(GemXray::Report.new(version: "1", ruby_version: "4.0", rails_version: nil, scanned_at: "now", results: results))
    end
    drb = 'Add gem "drb" to the Gemfile (bundle add drb), or update Rails to 7.0.10, which installs it'
    csv = 'Consider adding gem "csv" to Gemfile (bundle add csv)'

    expect(render.call(described_class.new, drb, csv, csv, severity: :info)).not_to include("To add")
    expect(render.call(described_class.new, drb, csv, csv).lines.last).to eq("To add the missing gems: bundle add csv drb")
    expect(render.call(GemXray::Formatters::Markdown.new, drb, csv)).to include("To add the missing gems:\n\n```\nbundle add csv drb\n```\n")
    expect(render.call(described_class.new, drb)).not_to include("To add the missing gems")
  end

  it "renders pinned redundant notes as additional tree lines" do
    report = GemXray::Report.new(
      version: GemXray::VERSION,
      ruby_version: "3.2.2",
      rails_version: "7.1.3",
      scanned_at: Time.now.iso8601,
      results: [
        GemXray::Result.new(
          gem_name: "puma",
          severity: :info,
          reasons: [
            GemXray::Result::Reason.new(type: :redundant, detail: "already installed as a dependency of rails", severity: :info),
            GemXray::Result::Reason.new(
              type: :redundant,
              detail: "version is pinned in Gemfile (~> 6.0), so this may be intentional",
              severity: :info
            )
          ]
        )
      ]
    )

    output = described_class.new.render(report)

    expect(output).to include("[INFO] puma (redundant)")
    expect(output).to include("└─ version is pinned in Gemfile (~> 6.0), so this may be intentional")
  end
end
