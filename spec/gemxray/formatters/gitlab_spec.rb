# frozen_string_literal: true

RSpec.describe GemXray::Formatters::Gitlab do
  def render(*results, directory: Dir.pwd)
    report = GemXray::Report.new(version: "1", ruby_version: "3.4", rails_version: nil, scanned_at: "now", results: results)
    JSON.parse(described_class.new(gemfile_path: File.join(directory, "Gemfile")).render(report))
  end

  def result(name, *reasons, **attributes)
    reasons = reasons.map { |type, severity, detail| GemXray::Result::Reason.new(type: type, detail: detail, severity: severity) }
    GemXray::Result.new(gem_name: name, reasons: reasons, suggestion: "Do something", **attributes)
  end

  around do |example|
    variables = %w[CI_PROJECT_DIR GITHUB_WORKSPACE].to_h { |name| [name, ENV.delete(name)] }
    example.run
  ensure
    ENV.update(variables)
  end

  it "has every property that GitLab requires" do
    foo = result("foo", [:unused, :danger, "not used"], [:redundant, :info, "comes with bar"], gemfile_line: 3)

    expect(render(foo)).to match(
      [
        { "description" => "foo: not used. Do something", "check_name" => "unused", "severity" => "critical",
          "fingerprint" => /\A\h{64}\z/, "location" => { "path" => "Gemfile", "lines" => { "begin" => 3 } } },
        { "description" => "foo: comes with bar. Do something", "check_name" => "redundant", "severity" => "info",
          "fingerprint" => /\A\h{64}\z/, "location" => { "path" => "Gemfile", "lines" => { "begin" => 3 } } }
      ]
    )
    expect(render(result("foo", [:unused, :danger, "not used"])).first.dig("location", "lines")).to eq("begin" => 1)
    expect(render).to eq([])
  end

  it "shows gems that only the code needs at the code, without making the finding a new one" do
    csv = result("csv", [:missing, :warning, "lib/a.rb requires csv"])
    csv.reasons.first.place = GemXray::Result::Location.new("#{Dir.pwd}/lib/a.rb", 4)
    placed = render(csv).first

    expect(placed["location"]).to eq("path" => "lib/a.rb", "lines" => { "begin" => 4 })
    expect(placed["fingerprint"]).to eq(render(result("csv", [:missing, :warning, "requires csv"])).first["fingerprint"])
    csv.merge!(result("csv", [:unused, :info, "not used"], gemfile_line: 3))
    expect(render(csv).map { |finding| finding["location"]["path"] }).to eq(%w[Gemfile Gemfile])
  end

  it "does not count the way into the bundle as a vulnerability" do
    vulnerable = result("foo", *["CVE-1", "installed through bar -> foo"].map { |detail| [:security_vulnerability, :danger, detail] })

    expect(render(vulnerable).first["description"]).to eq("foo: CVE-1. Do something")
  end

  it "shortens long lists of vulnerabilities" do
    reasons = %w[CVE-1-1 CVE-1-2 CVE-1-3].map { |id| [:security_vulnerability, :danger, "rack 1.0 is affected by #{id}"] }

    expect(render(result("rack", *reasons)).map { |finding| finding["description"] }).to eq(["rack 1.0 is affected by CVE-1-1 (and 2 more). Do something"])
  end

  it "knows the repository by a path with the separators of the system" do
    ENV["GITHUB_WORKSPACE"] = "#{Dir.pwd}/".tr("/", File::ALT_SEPARATOR || "/")

    expect(render(result("foo", [:unused, :danger, "x"])).first.dig("location", "path")).to eq("Gemfile")
  end

  it "names files relative to the repository and tells several Gemfiles apart" do
    ENV["CI_PROJECT_DIR"] = "/builds/app"
    first, second = %w[/builds/app /builds/app/engine].map { |directory| render(result("foo", [:unused, :danger, "x"]), directory: directory).first }

    expect([first, second].map { |finding| finding.dig("location", "path") }).to eq(%w[Gemfile engine/Gemfile])
    expect(first["fingerprint"]).not_to eq(second["fingerprint"])
  end
end
