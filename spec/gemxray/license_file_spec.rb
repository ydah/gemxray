# frozen_string_literal: true

require "rubygems/package"

RSpec.describe GemXray::LicenseFile do
  let(:mit) { standard_text("MIT") }
  let(:bsd) { standard_text("BSD-2-Clause") }

  def standard_text(name)
    File.read(File.join(GemXray.root, "data", "licenses", "#{name}.txt"))
  end

  def in_directory(files)
    Dir.mktmpdir do |dir|
      files.each { |name, content| File.write(File.join(dir, name), content) }
      yield dir
    end
  end

  it "names the license when every license file is one well-known text" do
    names = ->(files) { in_directory(files) { |dir| described_class.new.licenses_in(dir) } }

    expect(names.call("MIT-LICENSE" => mit)).to eq(["MIT"])
    expect(names.call("LICENSE.txt" => "Apache License\n   Version 2.0, January 2004\n")).to eq(["Apache-2.0"])
    mpl = "Mozilla Public License, version 2.0\n1.12. \"Secondary License\"\nmeans the GNU General Public License, Version 2.0\n"
    expect(names.call("LICENSE" => mpl)).to eq(["MPL-2.0"])
    expect(names.call("LICENCE" => bsd)).to eq(["BSD-2-Clause"])
    expect(names.call("LICENCE" => bsd[/^Redistribution.*/m])).to eq(["BSD-2-Clause"])
    expect(names.call("LICENSE" => standard_text("BSD-3-Clause"))).to eq(["BSD-3-Clause"])
    expect(names.call("LICENSE" => standard_text("ISC"))).to eq(["ISC"])
    expect(names.call("LICENSE" => "The MIT License\n\n#{mit}\nThe MIT License (MIT)\n\nCopyright (c) 2010-2026 Someone Else and other contributors of it\n\n#{mit[/^Permission.*/m]}")).to eq(["MIT"])
    expect(names.call("LICENSE-MIT" => mit, "LICENSE-BSD" => bsd)).to contain_exactly("MIT", "BSD-2-Clause")
    text = mit[/^Permission.*/m]
    ["Copyright (c) 2020 Foo #{text}", "Copyright (c) 2020 Foo\r#{text.tr("\n", "\r")}", "Copyright Foo Enterprise 2020\n#{text}", "(c) 2020 Foo Commercial Software\n#{text}"]
      .each { |license| expect(names.call("LICENSE" => license)).to eq(["MIT"]), license[0, 60] }
  end

  it "accepts a few other words, but not a whole condition more or less" do
    names = ->(text) { in_directory("LICENSE" => text) { |dir| described_class.new.licenses_in(dir) } }

    expect(names.call("#{mit}\n#{'word ' * 8}")).to eq(["MIT"])
    expect(names.call("#{mit}\n#{'word ' * 9}")).to eq([])
    expect(names.call(mit.delete_suffix(mit[/(?:\S+\s+){8}\z/]))).to eq(["MIT"])
    expect(names.call(mit.delete_suffix(mit[/(?:\S+\s+){9}\z/]))).to eq([])
    # Missing words do not make up for others.
    expect(names.call("#{mit.delete_suffix(mit[/(?:\S+\s+){3}\z/])}\n#{'word ' * 9}")).to eq([])
  end

  it "leaves out texts that limit their use" do
    ["Noncommercial use only.", "For personal use only.", "Not for use by companies.", "Free for educational use only.", "Companies must buy a license."].each do |limit|
      ["#{limit}\n\n#{mit}", "#{mit}\n#{limit}\n", mit.sub(/^Copyright.*/, "Copyright (c) 2020 Foo. #{limit}"), "Apache License, Version 2.0\n#{limit}\n"].each do |text|
        in_directory("LICENSE" => text) { |dir| expect(described_class.new.licenses_in(dir)).to be_empty, text }
      end
    end
  end

  it "leaves out texts that someone has to read" do
    [
      { "README.md" => mit }, { "LICENSE" => "All rights reserved" }, { "LICENSE" => mit, "COPYING" => "See the author" },
      { "LICENSE" => mit + bsd }, { "LICENSE" => "Mozilla Public License Version 1.1" }, { "LICENSE" => "#{mit}or the GNU General Public License" },
      { "LICENSE" => mit.sub("THE SOFTWARE IS", "The Software shall be used for Good, not Evil.\n\n\\0") },
      { "LICENSE" => "#{mit[/^Permission.*/m]}No one may sell this software or use it in a product that competes with ours.\n" },
      { "LICENSE" => "The files of the Enterprise Edition have their own license.\n\n#{mit}" },
      { "LICENSE" => "Commercial use of this software requires a license.\n\n#{mit}" }, { "LICENSE" => "#{mit}\nCommercial use is prohibited.\n" },
      { "LICENSE" => "Elastic License 2.0\n\nPortions are under the Apache License, Version 2.0." },
      { "LICENSE" => "Commons Clause License Condition v1.0\n\nApache License, Version 2.0" },
      { "LICENSE" => "#{standard_text('BSD-3-Clause')}Redistributions must be accompanied by the complete source code of the software.\n" }
    ].each do |files|
      in_directory(files) { |dir| expect(described_class.new.licenses_in(dir)).to eq([]) }
    end
  end

  it "reads the published package once" do
    in_directory("LICENSE" => mit, "code.rb" => "") do |dir|
      spec = Gem::Specification.new("some_gem", "1.0") do |config|
        config.summary = config.author = "test"
        config.files = %w[LICENSE code.rb]
      end
      package = Dir.chdir(dir) { File.expand_path(Gem::DefaultUserInteraction.use_ui(Gem::SilentUI.new) { Gem::Package.build(spec, true) }) }
      fetcher = instance_double(Gem::RemoteFetcher, download: package)
      allow(Gem::RemoteFetcher).to receive(:fetcher).and_return(fetcher)
      cache_dir = File.join(dir, "cache")

      2.times { expect(described_class.new(cache_dir: cache_dir).licenses_of("some_gem", "1.0")).to eq(["MIT"]) }
      expect(fetcher).to have_received(:download).once
      expect(Dir.glob("**/*", base: cache_dir)).to contain_exactly("some_gem-1.0", "some_gem-1.0/LICENSE")
    end
  end

  it "finds nothing without the package" do
    expect(described_class.new.licenses_of("some_gem", "1.0")).to eq([])
    expect(described_class.new.licenses_of("some_gem", "~> 1.0")).to eq([])
  end
end
