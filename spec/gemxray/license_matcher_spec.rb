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

    it "tells versions apart" do
      { "CDDL-1.1" => "CDDL-1.0", "MPL-1.0" => "MPL-1.1", "AFL-2.1" => "AFL-1.2", "OLDAP-2.2.1" => "OLDAP-2.1", "LGPL-2.0" => "LGPL-2.1" }
        .each { |license, allowed| expect(matcher.match?(license, [allowed])).to be(false), license }
      { "LGPL3" => "LGPL-3.0", "GPLv2" => "GPL-2.0", "MPL 1.1" => "MPL-1.1", "BlueOak-1.0" => "BlueOak-1.0.0" }
        .each { |license, allowed| expect(matcher.match?(license, [allowed])).to be(true), license }
    end

    it "understands SPDX expressions" do
      permitted = ->(license, *allowed) { matcher.match?(license, allowed) }

      expect(permitted.call("MIT OR GPL-3.0", "MIT")).to be(true)
      expect(permitted.call("MIT AND GPL-3.0", "MIT")).to be(false)
      expect(permitted.call("MIT AND GPL-3.0", "MIT", "GPL-3.0")).to be(true)
      expect(permitted.call("((MIT OR GPL-3.0) AND (Ruby OR ISC))", "MIT", "Ruby")).to be(true)
      expect(permitted.call("(MIT OR GPL-3.0) AND Ruby", "MIT")).to be(false)
      expect(permitted.call("GPL-2.0-or-later", "GPL-2.0", "MIT")).to be(false)
      expect(permitted.call("GPL-2.0 WITH Classpath-exception-2.0", "GPL-2.0")).to be(false)
      expect(permitted.call("\0", "MIT")).to be(false)
      expect(permitted.call("MIT (GPL-3.0 or Proprietary)", "MIT")).to be(false)
      expect(permitted.call("MIT (non-commercial and personal use only)", "MIT")).to be(false)
    end

    it "knows other names of the same license" do
      {
        "MPL-2.0" => "Mozilla Public License 2.0", "BSD-3-Clause" => "New BSD", "BSD-2-Clause" => "Simplified BSD License",
        "GPL-2.0" => "GPL-2.0-only", "GPL-2.0-or-later" => "GPL-2.0+", "LGPL-2.1" => "GNU Lesser General Public License v2.1", "MIT" => "Expat",
        "CC0-1.0" => "Creative Commons Zero v1.0 Universal"
      }.each { |allowed, license| expect(matcher.match?(license, [allowed])).to be(true), license }
      expect(matcher.match?("GNU Lesser General Public License v3.0", ["GPL-3.0"])).to be(false)
      expect(matcher.match?("GNU", ["The License"])).to be(false)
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
