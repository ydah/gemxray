# frozen_string_literal: true

RSpec.describe GemXray::Result do
  it "names the Gemfile with the shortest path" do
    with_project("Gemfile" => "", "app/models/a.rb" => "", "api/Gemfile" => "") do |dir|
      location = ->(path) { described_class::Location.new(path && File.join(File.realpath(dir), path), 3).to_s }

      Dir.chdir(dir) { expect([location.call("api/Gemfile"), location.call(nil)]).to eq(["api/Gemfile:3", "Gemfile:3"]) }
      Dir.chdir("#{dir}/app/models") { expect(location.call("Gemfile")).to eq("../../Gemfile:3") }
    end
  end

  def build_result(**overrides)
    defaults = {
      gem_name: "foo",
      gemfile_line: 5,
      gemfile_end_line: 5,
      gemfile_group: "development",
      reasons: [
        described_class::Reason.new(type: :unused, detail: "not used", severity: :warning)
      ]
    }
    described_class.new(**defaults.merge(overrides))
  end

  describe "#initialize" do
    it "stores all attributes" do
      result = build_result

      expect(result.gem_name).to eq("foo")
      expect(result.gemfile_line).to eq(5)
      expect(result.gemfile_end_line).to eq(5)
      expect(result.gemfile_group).to eq("development")
    end

    it "only suggests a removal for findings that justify it and keeps the advice of merged findings" do
      build = lambda do |type, suggestion = nil|
        reason = GemXray::Result::Reason.new(type: type, detail: type.to_s, severity: :danger)
        described_class.new(gem_name: "rack", reasons: [reason], suggestion: suggestion)
      end

      expect(build.call(:license_violation).suggestion).to eq("Review this entry in Gemfile")
      merged = build.call(:unused).merge!(build.call(:security_vulnerability, "Update rack")).merge!(build.call(:deprecated, "Replace rack"))
      expect(merged.suggestion).to eq("Update rack; Replace rack")
    end

    it "names a reason once when the gem is declared more than once" do
      build = ->(line, *details) { build_result(gemfile_line: line, reasons: details.map { |detail| described_class::Reason.new(type: :unused, detail: detail, severity: :warning) }) }
      merged = build.call(5, "not used").merge!(build.call(9, "not used", "another reason"))

      expect(merged.reasons.map(&:detail)).to eq(["not used", "another reason"])
      expect(merged.to_h.fetch(:gemfile_locations).map { |location| location.fetch(:line) }).to eq([5, 9])
    end

    it "puts the advice for the most severe finding first" do
      build = lambda do |severity, suggestion|
        described_class.new(gem_name: "rack", suggestion: suggestion, reasons: [described_class::Reason.new(type: :missing, detail: suggestion, severity: severity)])
      end

      expect(build.call(:info, "Add rack").merge!(build.call(:danger, "Update rack")).suggestion).to eq("Update rack; Add rack")
      expect(build.call(:danger, "Update rack").merge!(build.call(:info, "Add rack")).suggestion).to eq("Update rack; Add rack")
      expect(build.call(:info, "Add rack").merge!(build.call(:info, "Update rack")).suggestion).to eq("Add rack; Update rack")
    end

    it "leaves out general advice that something better replaces" do
      suggestion = lambda do |*findings|
        findings.map do |type, severity, text|
          described_class.new(gem_name: "old", reasons: [described_class::Reason.new(type: type, detail: "x", severity: severity)], suggestion: text)
        end.reduce(:merge!).suggestion
      end
      archived = [:archived, :warning, "Look for a fork or an alternative"]
      unmaintained = [:unmaintained, :warning, "Review old and consider a maintained alternative"]

      expect(suggestion.call(archived, unmaintained)).to eq("Look for a fork or an alternative")
      expect(suggestion.call(archived, [:deprecated_readme, :warning, "Replace old with new"], unmaintained)).to eq("Replace old with new")
      expect(suggestion.call([:unused, :danger], unmaintained)).to eq("Consider removing this entry from Gemfile")
      expect(suggestion.call([:unused, :warning], unmaintained)).to eq("Review old and consider a maintained alternative")
      expect(suggestion.call(unmaintained, [:license_violation, :danger, "Replace the gem, or accept it"])).to eq(
        "Replace the gem, or accept it; Review old and consider a maintained alternative"
      )
    end

    it "defaults suggestion when not provided" do
      suggestion = lambda do |*findings|
        reasons = findings.map { |type, severity| described_class::Reason.new(type: type, detail: "x", severity: severity) }
        described_class.new(gem_name: "foo", reasons: reasons).suggestion
      end

      expect(suggestion.call(%i[unused danger])).to eq("Consider removing this entry from Gemfile")
      expect(suggestion.call(%i[redundant warning])).to eq("Consider removing this entry from Gemfile")
      expect(suggestion.call(%i[unused warning], %i[redundant warning])).to eq("Remove this entry from Gemfile if you find no use of the gem")
      expect(suggestion.call(%i[unused info], %i[redundant info])).to eq("Keep this entry in Gemfile if it is intentional")
      expect(suggestion.call(%i[redundant info], %i[redundant warning])).to eq("Consider removing this entry from Gemfile")
    end

    it "defaults end_line to gemfile_line" do
      result = described_class.new(gem_name: "foo", gemfile_line: 10)
      expect(result.gemfile_end_line).to eq(10)
    end

    it "infers severity from reasons" do
      reasons = [
        described_class::Reason.new(type: :unused, detail: "not used", severity: :info),
        described_class::Reason.new(type: :redundant, detail: "redundant", severity: :danger)
      ]
      result = described_class.new(gem_name: "foo", reasons: reasons)
      expect(result.severity).to eq(:danger)
    end

    it "defaults severity to info when no reasons" do
      result = described_class.new(gem_name: "foo", reasons: [])
      expect(result.severity).to eq(:info)
    end
  end

  describe "#add_reason" do
    it "appends a reason and recalculates severity" do
      result = build_result
      expect(result.severity).to eq(:warning)

      result.add_reason(type: :redundant, detail: "redundant dep", severity: :danger)

      expect(result.reasons.length).to eq(2)
      expect(result.severity).to eq(:danger)
    end
  end

  describe "#merge!" do
    it "merges reasons from another result" do
      result1 = build_result
      result2 = described_class.new(
        gem_name: "foo",
        gemfile_line: 10,
        reasons: [described_class::Reason.new(type: :redundant, detail: "dup", severity: :danger)]
      )

      result1.merge!(result2)

      expect(result1.reasons.length).to eq(2)
      expect(result1.severity).to eq(:danger)
    end

    it "puts the most severe reasons first, and otherwise keeps the order" do
      build = ->(detail, severity) { described_class.new(gem_name: "foo").add_reason(type: :x, detail: detail, severity: severity) }
      merged = build.call("a", :warning).merge!(build.call("b", :info)).merge!(build.call("c", :danger)).merge!(build.call("d", :warning))

      expect(merged.reasons.map(&:detail)).to eq(%w[c a d b])
    end

    it "fills in what is missing from other" do
      result1 = described_class.new(gem_name: "foo", reasons: [])
      result2 = described_class.new(gem_name: "foo", gemfile_line: 10, gemfile_group: "test", provided_by: "bar", reasons: [])

      result1.merge!(result2)
      expect(result1).to have_attributes(gemfile_line: 10, gemfile_group: "test", provided_by: "bar")
    end
  end

  describe "#sort_key" do
    it "puts serious findings first, then those with a high CVSS score" do
      findings = [["a", :warning, 9.9], ["b", :danger, nil], ["c", :danger, 5.0], ["d", :danger, 7.5], ["e", :danger, nil], ["f", :info, nil]]
      results = findings.map do |gem_name, severity, cvss|
        described_class.new(gem_name: gem_name).add_reason(type: :unused, detail: "x", severity: severity)
                       .merge!(described_class.new(gem_name: gem_name).add_reason(type: :x, detail: "y", severity: severity, cvss: cvss))
      end

      expect(results.shuffle.sort_by(&:sort_key).map(&:gem_name)).to eq(%w[d c b e a f])
    end
  end

  describe "#reason_types" do
    it "returns unique types from reasons" do
      result = build_result
      result.add_reason(type: :unused, detail: "again", severity: :info)
      result.add_reason(type: :redundant, detail: "dup", severity: :warning)

      expect(result.reason_types).to eq(%i[unused redundant])
    end
  end

  describe "#type_label" do
    it "formats types with dashes and joins with +" do
      result = build_result
      result.add_reason(type: :version_redundant, detail: "v", severity: :info)

      expect(result.type_label).to eq("unused + version-redundant")
    end
  end

  describe "#danger?" do
    it "returns true when severity is danger" do
      result = build_result(severity: :danger)
      expect(result.danger?).to be true
    end

    it "returns false when severity is not danger" do
      result = build_result(severity: :warning)
      expect(result.danger?).to be false
    end
  end

  describe "#info?" do
    it "returns true when severity is info" do
      result = build_result(severity: :info)
      expect(result.info?).to be true
    end
  end

  describe "#cleanup_candidate?" do
    it "returns true for Gemfile-backed removal findings" do
      result = build_result

      expect(result.cleanup_candidate?).to be true
    end

    it "returns false for security-only findings" do
      result = build_result(
        reasons: [
          described_class::Reason.new(type: :security_vulnerability, detail: "vulnerable", severity: :danger)
        ],
        severity: :danger
      )

      expect(result.cleanup_candidate?).to be false
    end

    it "returns true when a security finding is merged with a cleanup finding" do
      result = build_result
      result.add_reason(type: :security_vulnerability, detail: "vulnerable", severity: :danger)

      expect(result.cleanup_candidate?).to be true
    end

    it "returns false for deprecated-only findings" do
      result = build_result(
        reasons: [
          described_class::Reason.new(type: :deprecated_yanked, detail: "yanked", severity: :danger)
        ],
        severity: :danger
      )

      expect(result.cleanup_candidate?).to be false
    end

    it "returns false for unmaintained-only findings" do
      result = build_result(
        reasons: [
          described_class::Reason.new(type: :unmaintained, detail: "stale", severity: :warning)
        ],
        severity: :warning
      )

      expect(result.cleanup_candidate?).to be false
    end

    it "returns false for license and archive findings, which concern gems still in use" do
      %i[license_violation license_unknown archived].each do |type|
        result = build_result(
          reasons: [described_class::Reason.new(type: type, detail: "in use", severity: :danger)],
          severity: :danger
        )

        expect(result.cleanup_candidate?).to be false
      end
    end

    it "returns false without a Gemfile line" do
      result = build_result(gemfile_line: nil, gemfile_end_line: nil)

      expect(result.cleanup_candidate?).to be false
    end
  end

  describe "#auto_removable?" do
    def result_with(*reasons)
      build_result(
        reasons: reasons.map { |type, severity| described_class::Reason.new(type: type, detail: "x", severity: severity) },
        severity: nil
      )
    end

    it "requires the removal finding itself to be danger" do
      expect(result_with(%i[unused danger])).to be_auto_removable
      expect(result_with(%i[unused danger], %i[security_vulnerability danger])).to be_auto_removable
      expect(result_with(%i[security_vulnerability danger], %i[redundant info])).not_to be_auto_removable
    end

    it "respects a lowered severity override" do
      result = result_with(%i[unused danger])
      result.severity = :info

      expect(result).not_to be_auto_removable
    end
  end

  describe "#to_h" do
    it "returns a hash representation" do
      result = build_result

      hash = result.to_h

      expect(hash[:gem_name]).to eq("foo")
      expect(hash[:severity]).to eq("warning")
      expect(hash[:reasons]).to be_an(Array)
      expect(hash[:reasons].first[:type]).to eq("unused")
      expect(hash[:gemfile_line]).to eq(5)
      expect(hash[:gemfile_group]).to eq("development")
      expect(hash[:suggestion]).to be_a(String)
    end
  end

  describe GemXray::Result::Reason do
    describe "#to_h" do
      it "returns type and detail" do
        reason = described_class.new(type: :unused, detail: "not used", severity: :warning)

        expect(reason.to_h).to eq({ type: "unused", detail: "not used" })
      end
    end
  end

  describe ".removable_together" do
    def result(name, type, provided_by: nil)
      described_class.new(
        gem_name: name, gemfile_line: 1, provided_by: provided_by,
        reasons: [described_class::Reason.new(type: type, detail: "", severity: :warning)]
      )
    end

    it "keeps a redundant gem when the entry that brings it in is removed as well" do
      results = [result("sinatra", :unused), result("rack", :redundant, provided_by: "sinatra")]

      expect(described_class.removable_together(results).map(&:gem_name)).to eq(["sinatra"])
    end

    it "removes redundant gems that remain installed through another entry" do
      results = [
        result("rack", :redundant, provided_by: "sinatra"),
        result("sinatra", :redundant, provided_by: "dashboard"),
        result("mustermann", :unused, provided_by: "gone")
      ]

      expect(described_class.removable_together(results)).to eq(results)
    end

    it "removes an unused gem together with the entry that brings it in" do
      both = result("rack", :redundant, provided_by: "sinatra").add_reason(type: :unused, detail: "", severity: :danger)
      results = [result("sinatra", :unused), both]

      expect(described_class.removable_together(results)).to eq(results)
    end

    it "removes control characters from text that comes from elsewhere" do
      text = "\e]0;title\a ok\n::error::x \u202Eb \xFF"
      reason = GemXray::Result::Reason.new(type: :deprecated, detail: text, severity: :warning)

      expect(reason.detail).to eq(" ]0;title  ok ::error::x  b \uFFFD")
      expect(described_class.new(gem_name: "rack", suggestion: text).advice).to eq(reason.detail)
    end

    it "keeps gems that only provide each other" do
      results = [result("a", :redundant, provided_by: "b"), result("b", :redundant, provided_by: "a")]

      expect(described_class.removable_together(results)).to be_empty
    end
  end
end
