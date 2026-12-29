---
title: Continuous integration
description: Run gemxray on every pull request, and choose what fails the build.
order: 8
---

## GitHub Actions

Save this as `.github/workflows/gemxray.yml`:

{% raw %}
```yaml
name: gemxray

on:
  pull_request:
  schedule:
    - cron: "0 0 * * 1"

permissions:
  contents: read

jobs:
  scan:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
      - uses: ruby/setup-ruby@v1
        with:
          ruby-version: "3.4"
          bundler-cache: true
      - run: gem install gemxray
      - run: gemxray scan --format github --ci --fail-on danger
        env:
          GITHUB_TOKEN: ${{ github.token }}
```
{% endraw %}

- `--format github` shows findings on their lines in the Gemfile. GitHub shows at most 10 errors and 10 warnings for each step, so gemxray prints the most severe ones first. The full list is on the summary page of the workflow run. A warning titled "gemxray" means that a part of the scan could not be done.
- `--ci --fail-on danger` fails the job for serious findings only. Every vulnerability counts as serious, unless you set [`security.danger_cvss`](../configuration/#security).
- If a lookup fails, for example because a server is down, the job still passes, and a warning tells you what is missing. Add `--strict` to fail the job instead.
- `GITHUB_TOKEN` lets the `archive` and `unmaintained` analyzers make enough requests to GitHub.
- `bundler-cache: true` installs your gems. gemxray then reads them from disk instead of downloading them.
- The weekly run finds new vulnerabilities even when nobody changes the Gemfile.

Set `ruby-version` to the version of your project, or leave it out if you have a `.ruby-version` file.

## Check only what a pull request changes

By default, a pull request also fails because of findings that were there before. With `--since`, gemxray reports only findings about:

- gems that the pull request adds, removes, or declares differently, and dependencies that come or go with them
- gems that become unused because the pull request deletes or changes the last code that uses them
- gems that the pull request removes from the lockfile, although the code still uses them
- `missing` gems that a changed file needs, or that a removed gem installed before
- gems that you no longer need, or that are `missing`, because the pull request updates Rails or changes the version of Ruby
- vulnerabilities, yanked versions, ended support, and license problems that another version of a gem, Bundler, or Ruby brings in
- everything in a project that the pull request adds with its Gemfile

Change two steps of the workflow above. The last one becomes two, so that the weekly run still reports all findings:

{% raw %}
```yaml
      - uses: actions/checkout@v7
        with:
          fetch-depth: 2
```

```yaml
      - if: github.event_name == 'pull_request'
        run: gemxray scan --since "HEAD^1" --format github --ci --fail-on danger
        env:
          GITHUB_TOKEN: ${{ github.token }}
      - if: github.event_name != 'pull_request'
        run: gemxray scan --format github --ci --fail-on danger
        env:
          GITHUB_TOKEN: ${{ github.token }}
```
{% endraw %}

For a pull request, GitHub checks out a merge commit. `HEAD^1` is the target branch before that merge. On your own machine, use the name of the branch, as in `gemxray scan --since origin/main`.

With `--fail-on danger`, a gem that the pull request removes although the code still uses it is in the report, but does not fail the step, because it is a `warning`. Leave out `--fail-on danger` in the step for pull requests to fail because of warnings, too.

Updates to another version of a gem do not count otherwise, so an update by Dependabot does not fail because of findings that the earlier version had, too. If an update brings in a new vulnerability, the report also lists the older ones of that gem. New vulnerabilities also appear without a pull request, and the weekly run finds them.

## Several Gemfiles in one repository

Scan them one after another in the same step:

{% raw %}
```yaml
      - run: |
          failed=0
          while IFS= read -r gemfile; do
            gemxray scan --gemfile "$gemfile" --format github --ci --fail-on danger || failed=1
          done < <(git ls-files '*Gemfile')
          exit $failed
        env:
          GITHUB_TOKEN: ${{ github.token }}
```
{% endraw %}

The findings appear in the right Gemfile, and later scans reuse what the first one downloaded. Add `--since "HEAD^1"` to [check only what a pull request changes](#check-only-what-a-pull-request-changes). A `.gemxray.yml` at the top of the repository applies to all scans. Without one, each scan uses the `.gemxray.yml` next to its Gemfile. `bundler-cache: true` only installs the gems of one Gemfile, and gemxray downloads the others that it needs to read.

## Comment on the pull request

`--format markdown` prints the findings as a table. To keep one comment up to date, add this step after the scan:

{% raw %}
```yaml
      - if: always() && github.event.pull_request.head.repo.full_name == github.repository
        run: |
          gemxray scan --since "HEAD^1" --format markdown > gemxray.md
          gh pr comment ${{ github.event.number }} --body-file gemxray.md --edit-last --create-if-none
        env:
          GH_TOKEN: ${{ github.token }}
          GITHUB_TOKEN: ${{ github.token }}
```
{% endraw %}

The job also needs the permission `pull-requests: write`. GitHub does not grant it to pull requests from forks, so the condition skips those, and the weekly run. `--edit-last` changes the last comment of the same user, so this step must be the only one that comments with `github.token`.

## GitHub code scanning

Annotations belong to a single run. To keep track of findings and dismiss them one by one, upload them to [code scanning](https://docs.github.com/en/code-security/code-scanning/introduction-to-code-scanning/about-code-scanning). Replace the last step of the workflow above with these:

{% raw %}
```yaml
      - run: gemxray scan --format sarif > gemxray.sarif
        env:
          GITHUB_TOKEN: ${{ github.token }}
      - uses: github/codeql-action/upload-sarif@v4
        with:
          sarif_file: gemxray.sarif
          category: gemxray
```
{% endraw %}

The job also needs the permission `security-events: write`. When you dismiss a vulnerable gem, a vulnerability that is found later still opens a new alert.

## GitLab

`--format gitlab` prints a [Code Quality report](https://docs.gitlab.com/ci/testing/code_quality/). GitLab compares it with the report of the target branch, and shows what is new in the merge request:

```yaml
gemxray:
  image: ruby:3.4
  script:
    - gem install gemxray
    - gemxray scan --format gitlab > gl-code-quality-report.json
  artifacts:
    reports:
      codequality: gl-code-quality-report.json
```

A `danger` is `critical` there, a `warning` is `major`, and an `info` is `info`. The job has to run on the target branch as well, or there is nothing to compare with. To fail the job, add `--ci --fail-on danger` to the command and `when: always` to `artifacts`.

To fail it only for findings that the merge request causes, add a job with [`--since`](#check-only-what-a-pull-request-changes):

```yaml
gemxray-changes:
  image: ruby:3.4
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
  variables:
    GIT_DEPTH: 0
  script:
    - gem install gemxray
    - gemxray scan --since "$CI_MERGE_REQUEST_DIFF_BASE_SHA" --ci --fail-on danger
```

`GIT_DEPTH: 0` fetches the whole history, because a shallow clone may lack the commit to compare with. `--since` needs Git, which images such as `ruby:3.4-slim` do not have.

## Other CI services

Only the exit status matters, so any service works:

```console
$ gem install gemxray
$ gemxray scan --ci --fail-on danger
```

Status 1 means that there are findings, or that the command failed. See [Exit status](../commands/#exit-status).

`--format junit` prints the findings as test results, which many services show on a page of their own. For CircleCI:

```yaml
      - run: |
          mkdir -p test-results/gemxray
          gemxray scan --format junit --ci --fail-on danger > test-results/gemxray/results.xml
      - store_test_results:
          path: test-results
```

For Jenkins, add `junit 'test-results/**/*.xml'` to the `post` section with the condition `always`. Findings below the level of `--fail-on` are skipped tests, so the page agrees with the exit status.

## Introduce it step by step

An existing project often starts with many findings. To avoid a red build on day one, you can [ignore the current findings](../output/#overrides) and fail the build only for new ones. Or [check only what a pull request changes](#check-only-what-a-pull-request-changes).

To work through the findings instead:

1. Run `gemxray scan` without `--ci`, and clean up what is easy.
2. Fail the build for vulnerabilities only, with `--only security --ci`.
3. Run all analyzers with `--fail-on danger`.
4. Change to `--fail-on warning` when the report stays empty.

Record the exceptions in [`.gemxray.yml`](../configuration/#silence-a-finding), so that everyone gets the same result.
