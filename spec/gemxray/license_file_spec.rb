# frozen_string_literal: true

require "rubygems/package"

RSpec.describe GemXray::LicenseFile do
  let(:mit) { "Copyright (c) 2026\n\nPermission is hereby granted, free of charge, to any person obtaining\na copy of this software\n" }
  let(:bsd) { "Redistribution and use in source and binary forms,\nwith or without modification, are permitted\n" }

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
    expect(names.call("LICENSE" => "#{bsd}Neither the name of the author\n")).to eq(["BSD-3-Clause"])
    expect(names.call("LICENSE-MIT" => mit, "LICENSE-BSD" => bsd)).to contain_exactly("MIT", "BSD-2-Clause")
  end

  it "leaves out texts that someone has to read" do
    [
      { "README.md" => mit }, { "LICENSE" => "All rights reserved" }, { "LICENSE" => mit, "COPYING" => "See the author" },
      { "LICENSE" => mit + bsd }, { "LICENSE" => "Mozilla Public License Version 1.1" }, { "LICENSE" => "#{mit}or the GNU General Public License" }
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
