# frozen_string_literal: true

require "open3"

# Runs against real repositories with a local remote. Only gh and bundler are replaced.
RSpec.describe GemXray::Editors::GithubPr do
  def git(dir, *arguments)
    output, status = Open3.capture2e("git", "-c", "init.defaultBranch=main", *arguments, chdir: dir)
    raise "git #{arguments.join(' ')} failed: #{output}" unless status.success?

    output.strip
  end

  # Processes start slowly on Windows, so examples copy a repository instead of creating their own.
  def repository(default_branch)
    root = File.join(SPEC_HOME, "repository-#{default_branch}")
    return root if File.directory?(root)

    dir = File.join(root, "app")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "Gemfile"), %(source "https://rubygems.org"\ngem "one"\ngem "two"\n))
    File.write(File.join(dir, "Gemfile.lock"), "old\n")
    git(root, "init", "--bare", "-b", default_branch, "remote.git")
    git(dir, "init", "-b", default_branch)
    git(dir, "config", "user.name", "Test")
    git(dir, "config", "user.email", "test@example.test")
    git(dir, "add", ".")
    git(dir, "commit", "-m", "init")
    git(dir, "remote", "add", "origin", "../remote.git")
    git(dir, "push", "-u", "origin", default_branch)
    git(dir, "remote", "set-head", "origin", default_branch)
    git(dir, "switch", "-c", "feature")
    root
  end

  def with_repository(default_branch: "main", **options)
    with_project({}) do |root|
      FileUtils.cp_r("#{repository(default_branch)}/.", root)
      dir = File.join(root, "app")

      yield described_class.new(build_config(dir, **options)), dir
    end
  end

  # Answers gh with +responses+ in turn, raising those that are errors, and records its arguments.
  def stub_gh(pull_request, *responses)
    calls = []
    allow(pull_request).to receive(:run!).and_wrap_original do |original, *command|
      next original.call(*command) unless command.first == "gh"

      calls << command
      response = responses.length > 1 ? responses.shift : responses.first
      response.is_a?(Exception) ? raise(response) : response
    end
    calls
  end

  def result(name, line)
    reason = GemXray::Result::Reason.new(type: :unused, detail: "#{name} is unused", severity: :danger)
    GemXray::Result.new(gem_name: name, gemfile_line: line, reasons: [reason])
  end

  let(:today) { Time.now.strftime("%Y%m%d") }

  it "pushes a cleanup branch from the default branch of the remote and returns to the current branch" do
    with_repository(default_branch: "trunk", github: { reviewers: ["someone"] }) do |pull_request, dir|
      git(dir, "commit", "--allow-empty", "-m", "unfinished work")
      gh = stub_gh(pull_request, "https://example.test/pr/1\n")

      outcome = pull_request.create([result("one", 2), result("absent", 3)], bundle_install: false)

      branch = "gemxray/cleanup-#{today}"
      expect(outcome).to include(branch: branch, pr_url: "https://example.test/pr/1")
      expect(git(dir, "show", "origin/#{branch}:Gemfile")).not_to include("one")
      expect(git(dir, "log", "--format=%s", "origin/#{branch}")).to eq("chore: remove one from Gemfile\ninit")
      expect(git(dir, "branch", "--show-current")).to eq("feature")
      expect(gh.first).to include("trunk", "chore: remove one from Gemfile", "--label", "cleanup")
      expect(gh.first.each_cons(2)).to include(["--reviewer", "someone"])
      expect(gh.first[gh.first.index("--body") + 1]).to include("one is unused").and(satisfy { |body| !body.include?("absent") })
    end
  end

  it "commits the file behind a Gemfile that is a link", skip: Gem.win_platform? do
    with_repository do |_pull_request, dir|
      File.symlink("Gemfile", File.join(dir, "Gemfile.next"))
      git(dir, "add", "Gemfile.next")
      git(dir, "commit", "-m", "link")
      git(dir, "branch", "-f", "main")
      pull_request = described_class.new(build_config(dir, gemfile_path: File.join(dir, "Gemfile.next")))
      stub_gh(pull_request, "https://example.test/pr/1\n")

      pull_request.create([result("one", 2)], bundle_install: false)

      branch = "origin/gemxray/cleanup-#{today}"
      expect(git(dir, "show", "#{branch}:Gemfile")).not_to include("one")
      expect(git(dir, "show", "#{branch}:Gemfile.next")).to eq("Gemfile")
      expect([git(dir, "status", "--porcelain"), git(dir, "branch", "--show-current")]).to eq(["", "feature"])
    end
  end

  it "commits the refreshed lockfile" do
    with_repository do |pull_request, dir|
      stub_gh(pull_request, "https://example.test/pr/1\n")
      allow_any_instance_of(GemXray::Editors::GemfileEditor).to receive(:bundle_install!) do
        File.write(File.join(dir, "Gemfile.lock"), "new\n")
      end

      outcome = pull_request.create([result("one", 2)])

      expect(outcome[:commits].length).to eq(2)
      expect(git(dir, "show", "origin/#{outcome[:branch]}:Gemfile.lock")).to eq("new")
      expect(File.read(File.join(dir, "Gemfile.lock"))).to eq("old\n")
    end
  end

  it "leaves out a lockfile that did not change or that Git ignores" do
    with_repository do |pull_request, dir|
      stub_gh(pull_request, "https://example.test/pr/1\n")
      allow_any_instance_of(GemXray::Editors::GemfileEditor).to receive(:bundle_install!) { File.write(File.join(dir, "new.txt"), "") }

      expect(pull_request.create([result("one", 2)])[:commits]).to eq(["chore: remove one from Gemfile"])
    end

    with_repository do |pull_request, dir|
      git(dir, "switch", "main")
      git(dir, "rm", "--cached", "Gemfile.lock")
      File.write(File.join(dir, ".gitignore"), "Gemfile.lock\n")
      git(dir, "add", ".gitignore")
      git(dir, "commit", "-m", "ignore")
      stub_gh(pull_request, "https://example.test/pr/1\n")
      allow_any_instance_of(GemXray::Editors::GemfileEditor).to receive(:bundle_install!) { File.write(File.join(dir, "Gemfile.lock"), "new\n") }

      expect(pull_request.create([result("one", 2)])[:commits]).to eq(["chore: remove one from Gemfile"])
      expect(File.read(File.join(dir, "Gemfile.lock"))).to eq("new\n")
    end
  end

  it "says so when none of the gems could be removed" do
    with_repository do |pull_request, dir|
      expect { pull_request.create([result("absent", 2)], bundle_install: false) }
        .to raise_error(GemXray::Error, /\Ano pull request was created\nabsent could not be removed safely; remove by hand\z/)
      expect(git(dir, "status", "--short", "--branch")).to eq("## feature")
      expect(git(dir, "branch", "--list", "gemxray/*")).to eq("")
      expect(git(dir, "ls-remote", "--heads", "origin")).not_to include("gemxray/")
    end
  end

  it "leaves the repository as it was when bundle install fails" do
    with_repository do |pull_request, dir|
      allow_any_instance_of(GemXray::Editors::GemfileEditor).to receive(:bundle_install!) do
        File.write(File.join(dir, "Gemfile.lock"), "half written\n")
        raise GemXray::Error, "bundle install failed"
      end

      expect { pull_request.create([result("one", 2)]) }.to raise_error(GemXray::Error, "bundle install failed")
      expect(git(dir, "status", "--short", "--branch")).to eq("## feature")
      expect(git(dir, "branch", "--list", "gemxray/*")).to eq("")
    end
  end

  it "leaves the repository as it was when a hook refuses the commit" do
    with_repository do |pull_request, dir|
      git(dir, "config", "core.hooksPath", ".git/hooks")
      File.write(File.join(dir, ".git/hooks/pre-commit"), "#!/bin/sh\necho refused >&2\nexit 1\n", perm: 0o755)

      expect { pull_request.create([result("one", 2)], bundle_install: false) }.to raise_error(GemXray::Error, /git commit failed: refused/)
      expect(git(dir, "status", "--short", "--branch")).to eq("## feature")
      expect(git(dir, "branch", "--list", "gemxray/*")).to eq("")
    end
  end

  it "says so when there is no repository" do
    with_project("Gemfile" => "") do |dir|
      expect { described_class.new(build_config(dir)).create([result("one", 2)]) }.to raise_error(GemXray::Error, /not a git repository/)
    end
  end

  it "creates one pull request per gem and goes on when one of them fails" do
    with_repository do |pull_request, dir|
      git(dir, "branch", "gemxray/cleanup-#{today}-one")
      gh = stub_gh(pull_request, "https://example.test/pr/2\n")

      outcome = pull_request.create([result("one", 2), result("two", 3)], per_gem: true, bundle_install: false)

      expect(outcome[:pull_requests].map { |item| item[:gem_name] }).to eq(["two"])
      expect(gh.first).to include("chore: remove two from Gemfile")
      expect(git(dir, "show", "origin/#{outcome[:branch]}:Gemfile")).to include("one")
      expect(pull_request.warnings.first).to include("no pull request for one", "already exists")
    end
  end

  it "does not repeat a cleanup whose branch is still on the remote" do
    with_repository do |pull_request, dir|
      git(dir, "push", "origin", "main:gemxray/cleanup-20200101-one", "main:gemxray/cleanup-20200101-two-more")
      stub_gh(pull_request, "https://example.test/pr/2\n")

      outcome = pull_request.create([result("one", 2), result("two", 3)], per_gem: true, bundle_install: false)

      expect(outcome[:pull_requests].map { |item| item[:gem_name] }).to eq(["two"])
      expect(pull_request.warnings).to contain_exactly(include("no pull request for one", "gemxray/cleanup-20200101-one is already on origin"))
      expect(git(dir, "branch", "--list", "gemxray/*-one")).to eq("")
    end
  end

  it "creates the pull request without labels that the repository does not have" do
    with_repository do |pull_request, _dir|
      gh = stub_gh(pull_request, GemXray::Error.new("could not add label: 'cleanup' not found"), "https://example.test/pr/1\n")

      expect(pull_request.create([result("one", 2)], bundle_install: false)[:pr_url]).to eq("https://example.test/pr/1")
      expect(gh.last).not_to include("--label")
      expect(pull_request.warnings).to contain_exactly(include("'cleanup' not found"))
    end
  end

  it "tells how to go on when only the pull request could not be created" do
    with_repository do |pull_request, dir|
      stub_const("ENV", ENV.to_h.except("GH_TOKEN", "GITHUB_TOKEN"))
      stub_gh(pull_request, GemXray::Error.new("gh pr create failed: HTTP 502"))
      message = nil
      expect { pull_request.create([result("one", 2)], bundle_install: false) }.to raise_error(GemXray::Error) { |error| message = error.message }
      expect(message).to include("HTTP 502", "gemxray/cleanup-#{today} is on origin")

      message[/run "(.+)"/, 1].split(" && ").each { |command| git(dir, *command.split.drop(1)) }
      second_run = described_class.new(pull_request.config)
      stub_gh(second_run, "https://example.test/pr/1\n")
      expect(second_run.create([result("one", 2)], bundle_install: false)[:pr_url]).to eq("https://example.test/pr/1")
    end
  end

  it "falls back to the GitHub API when gh fails and a token is available" do
    with_repository do |pull_request, _dir|
      stub_gh(pull_request, GemXray::Error.new("gh is not installed"))
      stub_const("ENV", ENV.to_h.merge("GH_TOKEN" => "token", "GITHUB_REPOSITORY" => "owner/repo"))
      client = instance_double(GemXray::Editors::GithubApiClient, create_pull_request: "https://example.test/pr/1", warnings: ["no labels"])
      allow(GemXray::Editors::GithubApiClient).to receive(:new).with(token: "token", repository: "owner/repo").and_return(client)

      expect(pull_request.create([result("one", 2)], bundle_install: false)[:pr_url]).to eq("https://example.test/pr/1")
      expect(client).to have_received(:create_pull_request).with(hash_including(base: "main", labels: %w[dependencies cleanup]))
      expect(pull_request.warnings).to eq(["no labels"])
    end
  end

  it "finds the repository in the address of the remote" do
    in_ci = ENV.delete("GITHUB_REPOSITORY")
    with_repository do |pull_request, dir|
      repository = lambda do |address|
        git(dir, "remote", "set-url", "origin", address)
        pull_request.send(:repository_slug)
      end

      %w[
        https://github.com/owner/my.repo https://github.com/owner/my.repo.git https://github.com/owner/my.repo/ https://user:token@github.com/owner/my.repo.git
        git@github.com:owner/my.repo.git ssh://git@github.com/owner/my.repo.git ssh://git@ssh.github.com:443/owner/my.repo.git git@github.com-work:owner/my.repo.git
      ].each { |address| expect(repository.call(address)).to eq("owner/my.repo"), address }
      %w[https://gitlab.com/owner/repo.git https://notgithub.com/owner/repo https://example.com/github.com/owner/repo].each do |address|
        expect { repository.call(address) }.to raise_error(GemXray::Error, /cannot determine GitHub repository/), address
      end
    end
  ensure
    ENV["GITHUB_REPOSITORY"] = in_ci
  end

  it "refuses to start with uncommitted changes" do
    with_repository do |pull_request, dir|
      File.write(File.join(dir, "Gemfile"), "changed")

      expect { pull_request.create([result("one", 2)]) }.to raise_error(GemXray::Error, /worktree must be clean/)
    end
  end

  it "keeps the pull request body out of error messages" do
    with_repository do |pull_request, _dir|
      expect { pull_request.send(:run!, "gemxray-no-such-command") }.to raise_error(GemXray::Error, "gemxray-no-such-command is not installed")
      expect { pull_request.send(:run!, "git", "log", "--body", "secret text") }.to raise_error(GemXray::Error) { |error|
        expect(error.message).to start_with("git log failed: ")
      }
    end
  end
end
