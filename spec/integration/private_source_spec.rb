# frozen_string_literal: true

RSpec.describe "gems from a private source" do
  it "does not name them to public services" do
    lock = "GEM\n  remote: https://gems.example.com/\n  specs:\n    inhouse-dep (1.0.0)\n    inhouse-tool (1.0.0)\n      inhouse-dep\n      railties (< 8)\n\n" \
           "GEM\n  remote: https://rubygems.org/\n  specs:\n    rack (2.0.8)\n    railties (7.0.8)\n\n" \
           "PLATFORMS\n  ruby\n\nDEPENDENCIES\n  inhouse-tool!\n  rack\n  railties\n"
    advisories = %w[inhouse-dep inhouse-tool rack].to_h do |name|
      ["advisories/gems/#{name}/CVE-2020-1.yml", %(gem: #{name}\ncve: 2020-1\ntitle: Vulnerable\npatched_versions:\n  - ">= 2.1.0"\n)]
    end
    gemfile = %(source "https://rubygems.org"\ngem "rack"\ngem "railties"\nsource("https://gems.example.com") { gem "inhouse-tool" }\n)
    allow(GemXray::HttpClient).to receive(:new).and_return(http = FakeHttp.new)
    allow(http).to receive_messages(close: nil, failure_messages: [])
    files = { "Gemfile" => gemfile, "app.rb" => "puts 1\n" }.merge(advisories)
    with_project(files.merge("Gemfile.lock" => lock)) do |dir|
      config = build_config(dir, only: GemXray::Scanner::ANALYZERS.keys, rails_version: "8.0", ruby_version: "4.0",
                                 license: { enabled: true, allowed: ["MIT"] }, security: { enabled: true, advisory_db_path: File.join(dir, "advisories") })
      results = GemXray::Scanner.new(config).run.results

      expect(results.map(&:gem_name)).to include("inhouse-dep", "inhouse-tool", "rack")
      expect(http.requests.grep(/rack/)).not_to be_empty
      expect(http.requests.grep(/inhouse/)).to be_empty
    end

    http.requests.clear
    with_project(files) do |dir|
      GemXray::Scanner.new(build_config(dir, only: GemXray::Scanner::ANALYZERS.keys, license: { enabled: true, allowed: ["MIT"] })).run

      expect(http.requests.grep(/rack/)).not_to be_empty
      expect(http.requests.grep(/inhouse/)).to be_empty
    end
  end
end
