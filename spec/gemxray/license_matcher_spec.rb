# frozen_string_literal: true

RSpec.describe GemXray::LicenseMatcher do
  subject(:matcher) { described_class.new }

  describe "#match?" do
    it "matches exact license names" do
      expect(matcher.match?("MIT", ["MIT"])).to be true
    end

    it "matches case-insensitively" do
      expect(matcher.match?("mit", ["MIT"])).to be true
    end

    it "matches via fingerprint normalization" do
      expect(matcher.match?("The MIT License", ["MIT"])).to be true
    end

    it "matches Apache variants" do
      expect(matcher.match?("Apache License, Version 2.0", ["Apache-2.0"])).to be true
    end

    it "matches other ways to write the same license, but not another version" do
      { "Apache 2" => "Apache-2.0", "Apache v2.0" => "Apache-2.0", "GPLv2" => "GPL-2.0", "3-clause BSD" => "BSD-3-Clause", "MIT License (MIT)" => "MIT" }
        .each { |written, allowed| expect(matcher.match?(written, [allowed])).to be(true), written }
      { "LGPL-2.1" => "LGPL-2.0", "GPL-3.0" => "GPL-2.0", "GPL-2.0-or-later" => "GPL-2.0-only", "LGPL-3.0" => "GPL-3.0", "BSD-2-Clause" => "BSD-3-Clause",
        "Apache-2.0" => "Apache", "CC-BY-4.0" => "CC-BY-NC-4.0", "AGPL-3.0" => "GPL-3.0" }
        .each { |written, allowed| expect(matcher.match?(written, [allowed])).to be(false), written }
    end

    it "returns false when no match found" do
      expect(matcher.match?("GPL-3.0", ["MIT", "Apache-2.0"])).to be false
    end

    it "returns false with empty allowed list" do
      expect(matcher.match?("MIT", [])).to be false
    end

    it "handles BSD variants" do
      expect(matcher.match?("BSD 2-Clause", ["BSD-2-Clause"])).to be true
    end
  end
end
