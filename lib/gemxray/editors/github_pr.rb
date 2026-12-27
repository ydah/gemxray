# frozen_string_literal: true

require "open3"
require "pathname"

module GemXray
  module Editors
    class GithubPr
      # Also ssh://git@ssh.github.com:443/owner/repo.git, and names for several SSH keys such as git@github.com-work:owner/repo.git
      REMOTE_PATTERN = %r{\A(?:\w+://)?(?:[^@/]+@)?(?:www\.|ssh\.)?github\.com(?:-[\w.-]+)?(?::\d+/|[:/])([^/]+/[^/]+?)(?:\.git)?/?\z}i.freeze

      attr_reader :config, :warnings

      def initialize(config)
        @config = config
        @warnings = []
      end

      def create(results, per_gem: config.github_per_gem?, bundle_install: config.github_bundle_install?, comment: false)
        ensure_git_repository!
        ensure_clean_worktree!

        batches = per_gem ? results.map { |result| [branch_name_for(result.gem_name), [result]] } : [[branch_name_for, results]]
        pull_requests = returning_to_current_branch do
          batches.filter_map do |branch_name, batch|
            create_cleanup(batch, branch_name, bundle_install: bundle_install, comment: comment)
          rescue Error => e
            raise unless per_gem

            warnings << "no pull request for #{batch.first.gem_name}: #{e.message}"
            nil
          end
        end

        raise Error, ["no pull request was created", *warnings].join("\n") if pull_requests.empty?

        primary = pull_requests.first
        {
          branch: primary[:branch],
          commits: primary[:commits],
          pr_url: primary[:pr_url],
          pull_requests: pull_requests
        }
      end

      private

      # Returns nil when none of the entries could be removed.
      def create_cleanup(results, branch_name, bundle_install:, comment:)
        earlier = earlier_branch(branch_name)
        raise Error, "#{earlier} is already on origin. Merge its pull request if there is one, or delete the branch" if earlier

        run!("git", "switch", base_branch)
        run!("git", "switch", "-c", branch_name)
        pushed = false
        touched = [config.lockfile_path]

        editor = GemfileEditor.new(config.gemfile_path)
        outcome = editor.apply(results, dry_run: false, comment: comment, backup: false)
        warnings << "#{outcome.skipped.join(', ')} could not be removed safely; remove by hand" if outcome.skipped.any?
        removed = outcome.removed
        return if removed.empty?

        touched += outcome.edited_paths
        commits = [stage_and_commit!(commit_message_for(removed), *outcome.edited_paths.map { |path| relative_path(path) })]
        lockfile_commit = install_and_commit_lockfile(editor) if bundle_install
        commits << lockfile_commit if lockfile_commit

        run!("git", "push", "-u", "origin", branch_name)
        pushed = true
        removed_results = results.select { |result| removed.include?(result.gem_name) }
        pr_url = create_pull_request!(removed_results, commits.first, branch_name)
        { gem_name: (removed.first if removed.one?), gem_names: removed, branch: branch_name, commits: commits, pr_url: pr_url }
      ensure
        discard_branch(branch_name, touched) if pushed == false
      end

      # A run on another day would otherwise open a second pull request for the same cleanup.
      def earlier_branch(branch_name)
        @remote_branches ||= run!("git", "ls-remote", "--heads", "origin", "gemxray/cleanup-*").scan(%r{refs/heads/(\S+)}).flatten
        undated = ->(name) { name.sub(/(?<=\Agemxray\/cleanup-)\d{8}/, "") }
        @remote_branches.find { |name| undated.call(name) == undated.call(branch_name) }
      end

      def returning_to_current_branch
        branch = run!("git", "branch", "--show-current").strip
        origin = branch.empty? ? ["--detach", run!("git", "rev-parse", "HEAD").strip] : [branch]
        yield
      ensure
        run!("git", "switch", *origin) if origin
      end

      # The worktree was clean before, so the only changes to these files are the ones made here.
      def discard_branch(branch_name, paths)
        paths.each do |path|
          file = relative_path(path)
          run!("git", "restore", "--staged", "--worktree", file) unless run!("git", "ls-files", file).empty?
        end
        run!("git", "switch", base_branch)
        run!("git", "branch", "-D", branch_name)
      rescue Error => e
        warnings << "branch #{branch_name} could not be cleaned up: #{e.message}"
      end

      def base_branch
        @base_branch ||= config.github_base_branch || remote_default_branch || "main"
      end

      def remote_default_branch
        run!("git", "symbolic-ref", "--short", "refs/remotes/origin/HEAD").strip.delete_prefix("origin/")
      rescue Error
        nil
      end

      def commit_message_for(removed)
        removed.one? ? "chore: remove #{removed.first} from Gemfile" : "chore: sweep redundant gems"
      end

      def install_and_commit_lockfile(editor)
        editor.bundle_install!
        lockfile = config.lockfile_path
        return nil unless File.exist?(lockfile)
        return nil unless tracked_changes?(relative_path(lockfile))

        stage_and_commit!("chore: refresh #{File.basename(lockfile)} after gem sweep", relative_path(lockfile))
      end

      def stage_and_commit!(message, *files)
        run!("git", "add", *files)
        run!("git", "commit", "-m", message)
        message
      end

      def create_pull_request!(results, title, branch_name)
        body = build_pr_body(results, branch_name)
        create_pull_request_with_gh(title: title, body: body, branch_name: branch_name) || create_pull_request_with_api(
          title: title,
          body: body,
          branch_name: branch_name
        )
      rescue Error => e
        raise Error, "#{e.message}\nThe branch #{branch_name} is on origin. Open its pull request yourself, " \
                     "or run \"git push origin --delete #{branch_name} && git branch -D #{branch_name}\" and try again"
      end

      def build_pr_body(results, branch_name)
        <<~BODY
          ## Summary

          gemxray generated this cleanup on branch `#{branch_name}`.

          ## Removed Gems

          #{results.map { |result| "- `#{result.gem_name}`" }.join("\n")}

          ## Detection Grounds

          #{results.map { |result| "- `#{result.gem_name}`: #{result.reasons.map(&:detail).join(' / ')}" }.join("\n")}

          ## Checklist

          - [ ] App boot check
          - [ ] Primary workflow check
          - [ ] `bundle exec rake spec`
        BODY
      end

      def ensure_git_repository!
        run!("git", "rev-parse", "--git-dir")
      end

      def ensure_clean_worktree!
        raise Error, "git worktree must be clean before creating a cleanup PR" if tracked_changes?
      end

      def run!(*command)
        stdout, stderr, status = Open3.capture3(*command, chdir: config.project_root)
        return stdout if status.success?

        message = [stderr, stdout].map(&:strip).reject(&:empty?).first
        raise Error, "#{command.take_while { |argument| !argument.start_with?('-') }.join(' ')} failed: #{message}"
      rescue Errno::ENOENT
        raise Error, "#{command.first} is not installed"
      end

      # Gemfile.next is often a link to the Gemfile, and Git only sees a change in the file behind it.
      def relative_path(path)
        Pathname.new(path).realdirpath.relative_path_from(Pathname.new(config.project_root).realpath).to_s
      end

      def tracked_changes?(*paths)
        args = ["git", "status", "--short"]
        args.concat(paths) unless paths.empty?
        !run!(*args).strip.empty?
      rescue Error
        true
      end

      def create_pull_request_with_gh(title:, body:, branch_name:)
        command = ["gh", "pr", "create", "--base", base_branch, "--head", branch_name, "--title", title, "--body", body]
        command += config.github_reviewers.flat_map { |reviewer| ["--reviewer", reviewer] }
        run_with_labels!(command).strip
      rescue Error => e
        @gh_failure = e.message
        nil
      end

      # gh refuses to create a pull request with a label that the repository does not have.
      def run_with_labels!(command)
        run!(*command, *config.github_labels.flat_map { |label| ["--label", label] })
      rescue Error => e
        raise unless e.message.match?(/label.*not found/i)

        warnings << "the pull request has no labels: #{e.message[/[^\n]*label[^\n]*/i]}"
        run!(*command)
      end

      def create_pull_request_with_api(title:, body:, branch_name:)
        token = ENV["GH_TOKEN"] || ENV["GITHUB_TOKEN"]
        raise Error, "#{@gh_failure} (set GH_TOKEN or GITHUB_TOKEN to use the GitHub API instead)" if token.to_s.empty?

        client = GithubApiClient.new(token: token, repository: repository_slug)
        client.create_pull_request(
          base: base_branch,
          head: branch_name,
          title: title,
          body: body,
          labels: config.github_labels,
          reviewers: config.github_reviewers
        ).tap { warnings.concat(client.warnings) }
      end

      def repository_slug
        return ENV["GITHUB_REPOSITORY"] unless ENV["GITHUB_REPOSITORY"].to_s.empty?

        remote = run!("git", "remote", "get-url", "origin").strip
        remote[REMOTE_PATTERN, 1] || raise(Error, "cannot determine GitHub repository from git remote")
      end

      def branch_name_for(gem_name = nil)
        suffix = sanitize_branch_component(gem_name)
        base = "gemxray/cleanup-#{Time.now.strftime('%Y%m%d')}"
        suffix.empty? ? base : "#{base}-#{suffix}"
      end

      def sanitize_branch_component(value)
        value.to_s.downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-+|-+\z/, "")
      end
    end
  end
end
