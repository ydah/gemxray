# frozen_string_literal: true

RSpec.describe GemXray::Formatters::Github do
  def render(*results, gemfile_path: File.join(Dir.pwd, "apps/web/Gemfile"))
    report = GemXray::Report.new(version: "1", ruby_version: "3.4", rails_version: nil, scanned_at: "now", results: results)
    described_class.new(gemfile_path: gemfile_path).render(report)
  end

  def result(severity:, detail:, **attributes)
    reason = GemXray::Result::Reason.new(type: :unused, detail: detail, severity: severity)
    GemXray::Result.new(gem_name: "foo", reasons: [reason], suggestion: "Remove it", **attributes)
  end

  around do |example|
    workspace = ENV.delete("GITHUB_WORKSPACE")
    example.run
  ensure
    ENV["GITHUB_WORKSPACE"] = workspace
  end

  it "points annotations at the Gemfile lines" do
    expect(render(result(severity: :danger, detail: "not used", gemfile_line: 3, gemfile_end_line: 5)))
      .to eq("::error file=apps/web/Gemfile,line=3,endLine=5,title=foo (unused)::not used%0ARemove it")
  end

  it "points at another file only if that is in the repository" do
    place = ->(path) { render(result(severity: :info, detail: "x", gemfile_path: path, gemfile_line: 3))[/file=.*(?=,title)/] }

    expect(place.call(File.join(Dir.pwd, "shared/Gemfile.common"))).to eq("file=shared/Gemfile.common,line=3,endLine=3")
    expect(place.call(File.expand_path("../Gemfile.common", Dir.pwd))).to eq("file=apps/web/Gemfile")
    outside = render(result(severity: :info, detail: "x", gemfile_line: 3), gemfile_path: File.expand_path("../Gemfile", Dir.pwd))
    expect(outside).to include("/Gemfile,line=3,")
  end

  it "maps severities and leaves out unknown lines" do
    expect(render(result(severity: :warning, detail: "x"))).to start_with("::warning file=apps/web/Gemfile,title=")
    expect(render(result(severity: :info, detail: "x"))).to start_with("::notice ")
  end

  it "escapes text that would break the workflow command" do
    expect(render(result(severity: :info, detail: "100%\n::error::injected"))).to end_with(
      "::100%25 ::error::injected%0ARemove it"
    )
  end

  it "says so when there is nothing to report" do
    expect(render).to eq("No issues found.")
  end

  it "shows warnings about the run first" do
    report = GemXray::Report.new(version: "1", ruby_version: "3.4", rails_version: nil, scanned_at: "now", results: [],
                                 warnings: ["100% offline"])

    expect(described_class.new(gemfile_path: "Gemfile").render(report))
      .to eq("::warning title=gemxray::100%25 offline\nNo issues found.")
  end
end
