<h1 align="center">
  <a href="https://ydah.github.io/gemxray/"><img src="docs/gem.svg" width="80" alt=""></a><br>
  gemxray
</h1>

<p align="center">
  <a href="https://rubygems.org/gems/gemxray"><img src="https://img.shields.io/gem/v/gemxray?style=flat-square&amp;label=gem&amp;color=319e8c&amp;logo=rubygems&amp;logoColor=white" alt="RubyGems version"></a>
  <a href="gemxray.gemspec"><img src="https://img.shields.io/badge/Ruby-3.1%2B-cc342d?style=flat-square&amp;logo=ruby&amp;logoColor=white" alt="Ruby &gt;= 3.1.0"></a>
  <a href="https://github.com/ydah/gemxray/actions/workflows/main.yml"><img src="https://img.shields.io/github/actions/workflow/status/ydah/gemxray/main.yml?style=flat-square&amp;branch=main&amp;label=CI" alt="CI status"></a>
</p>

<p align="center">
  <a href="https://ydah.github.io/gemxray/">Website</a> · <a href="https://ydah.github.io/gemxray/reference/">Reference Guide</a> · <a href="#installation">Installation</a> · <a href="#quick-start">Quick Start</a> · <a href="#configuration">Configuration</a>
</p>

A CLI that highlights gems you can likely remove from a Ruby project's `Gemfile`, checks license compliance, detects archived, unmaintained, or deprecated dependencies, and reports vulnerable gems.

GemXray combines nine analyzers to find issues in your Gemfile and lockfile:

| Analyzer | What it detects | Default |
| --- | --- | --- |
| `unused` | No `require`, constant, executable, config file mention, gemspec dependency, or Rails autoload signal was found. | On |
| `redundant` | Another top-level gem installed in the same groups already brings the gem in through `Gemfile.lock`. | On |
| `version` | The gem is a default gem or a part of your Ruby version, or your Rails version already provides its features. With `--ruby` or `--rails`, also locked gems that do not allow that version. | On |
| `missing` | Code requires a gem that your Ruby version only bundles, such as `csv` since Ruby 3.4, but `Gemfile.lock` does not contain it. Or the application uses a gem that the Gemfile only has for development or tests. With `--ruby`, also locked gems that no longer load with that version. As `info`, a gem that the code requires, but that is only there because another gem installs it. | On |
| `license` | Gem license is not in the configured allowed list or is unknown. | On |
| `archive` | Gem's source repository on GitHub has been archived. | On |
| `security` | A locked gem version, or the version of Ruby or Bundler, matches a known ruby-advisory-db vulnerability, or Ruby or Rails no longer receives security fixes. | On |
| `deprecated` | The locked version was yanked from RubyGems, the installed gem's post-install message says deprecated, or the README announces the end of the project. | On |
| `unmaintained` | GitHub source repository has had no commits or releases for the configured threshold. | On |

## Table of Contents

- [Installation](#installation)
- [Quick Start](#quick-start)
- [Commands](#commands)
  - [Shared analysis options](#shared-analysis-options)
  - [`scan`](#scan)
  - [`clean`](#clean)
  - [`pr`](#pr)
  - [`licenses`](#licenses)
  - [`init`](#init)
  - [`version`](#version)
  - [`help`](#help)
- [Severity](#severity)
- [Configuration](#configuration)
  - [License fields](#license-fields)
  - [Archive fields](#archive-fields)
  - [Security fields](#security-fields)
  - [Deprecated fields](#deprecated-fields)
  - [Unmaintained fields](#unmaintained-fields)
- [Development](#development)
- [Contributing](#contributing)
- [License](#license)

## Installation

Add the gem to your toolchain:

```bash
bundle add gemxray --group development
```

Or install it directly:

```bash
gem install gemxray
```

If you install the gem globally, replace `bundle exec gemxray` with `gemxray` in the examples below.

## Quick Start

Generate a starter config:

```bash
bundle exec gemxray init
```

Scan the current project:

```bash
bundle exec gemxray scan
```

Use structured output for CI or scripts:

```bash
bundle exec gemxray scan --format json --ci --fail-on danger
bundle exec gemxray scan --only unused,version --severity warning
bundle exec gemxray scan --format github --ci
bundle exec gemxray scan --only license,archive,security,deprecated,unmaintained
```

Preview or apply Gemfile cleanup:

```bash
bundle exec gemxray clean --dry-run
bundle exec gemxray clean
bundle exec gemxray clean --auto-fix
```

Create a cleanup branch and open a pull request:

```bash
bundle exec gemxray pr
bundle exec gemxray pr --per-gem --no-bundle
```

Target a different project by passing a Gemfile path:

```bash
bundle exec gemxray scan --gemfile path/to/Gemfile
```

## Commands

If you run `gemxray` without a command, it behaves as `gemxray scan`.

| Command | Purpose | Useful options |
| --- | --- | --- |
| `scan` | Analyze the Gemfile and print findings. | `--format`, `--only`, `--severity`, `--ci`, `--fail-on`, `--strict`, `--since`, `--gemfile`, `--config` |
| `clean` | Remove selected gems from `Gemfile`. | `--dry-run`, `--auto-fix`, `--comment`, `--[no-]bundle` |
| `pr` | Create a branch, commit the cleanup, and open a GitHub PR. | `--per-gem`, `--[no-]bundle`, `--comment` |
| `why` | Show what uses a gem, and which gems need it. | `--format`, `--gemfile`, `--config` |
| `licenses` | List licenses for all gems in the Gemfile, or write a software bill of materials (SBOM). | `--all`, `--format`, `--gemfile`, `--config`, `--no-cache` |
| `init` | Write a starter `.gemxray.yml`. | `--force` |
| `version` | Print the installed gemxray version. | none |
| `help` | Print top-level help. | none |

### Shared analysis options

`scan`, `clean`, and `pr` all build the same report first, so the options below change which findings are available to print, remove, or turn into pull requests.

- `--gemfile PATH`
  Selects the target Gemfile. This also changes the project root used for file edits, `bundle install`, and git operations, because the project root is derived from the Gemfile directory.
- `--config PATH`
  Loads a specific `.gemxray.yml` instead of the default file in the current working directory or next to the Gemfile.
- `--only unused,redundant,version,missing,license,archive,security,deprecated,unmaintained`
  Restricts analysis to the listed analyzers. This accepts a comma-separated list. For example, `--only unused` means `clean` and `pr` only act on unused-gem findings. Using `--only` with `license`, `archive`, `security`, `deprecated`, or `unmaintained` enables those analyzers even if they are not enabled in config.
- `--except LIST`
  Leaves out the listed analyzers and keeps the others, for example `--except license`.
- `--ruby VERSION`
  Checks against another Ruby version than the one the project uses. Run `gemxray scan --only version,missing --ruby 4.1` before an upgrade to find gems that do not allow the new version or no longer load with it, and gems that it no longer ships as default gems.
- `--rails VERSION`
  Checks against another Rails version than the one the project uses. Run `gemxray scan --only version --rails 8.0` before an upgrade to find gems that do not allow the new version, and gems whose features it has built in.
- `--severity info|warning|danger`
  Filters the report to findings at or above the selected severity. This happens before command-specific behavior, so hidden findings are also excluded from `clean`, `pr`, and `scan --ci`.
- `--format terminal|json|yaml|markdown|github|sarif|gitlab|junit|overrides`
  Controls output format for `scan`. `markdown` prints a table for comments on pull requests. `overrides` prints settings that ignore the current findings, ready for `.gemxray.yml`. `github` prints GitHub Actions annotations that point at the Gemfile, and adds all findings to the job summary. `sarif` prints a report for GitHub code scanning and other tools. `gitlab` prints a Code Quality report for GitLab. `junit` prints test results for CircleCI, Jenkins, and others. `clean` and `pr` currently accept the option because they share the same parser, but they do not render the report, so `--format` has no visible effect on those commands today.
- `--ci`
  Only changes `scan`. When enabled, `scan` exits with status `1` if any reported finding matches `--fail-on` or `ci_fail_on` from config. `clean` and `pr` currently accept the flag but do not use it.
- `--fail-on info|warning|danger`
  Only changes `scan`, and only matters together with `--ci`. It sets the minimum reported severity that should return exit code `1`. `clean` and `pr` currently accept the flag but do not use it.
- `--strict`
  Only changes `scan`, and only matters together with `--ci`. The exit status also becomes `1` when gemxray prints a warning, for example because it could not download the advisories.
- `--no-cache`
  Ignores cached RubyGems, GitHub, and advisory data for this run.
- `-h`, `--help`
  Prints help for the current command and exits with status `0`.

### `scan`

`scan` analyzes the target project, formats the resulting report, prints it to standard output, and exits without changing any files.

Behavior:

- It runs the selected analyzers, merges findings per gem, applies severity overrides, filters the report by `--severity`, and sorts results by severity, CVSS score, and gem name.
- With `--format terminal`, it prints a human-readable tree. With `json` or `yaml`, it prints machine-readable output including summary counts and warnings.
- When a lookup fails, for example because of a GitHub rate limit, a warning on standard error says which results may be incomplete.
- Without `--ci`, a successful scan exits with status `0` even if findings exist.
- With `--ci`, the exit status becomes `1` when any reported finding reaches `--fail-on` or `ci_fail_on`.

```bash
bundle exec gemxray scan
bundle exec gemxray scan --format json --ci --fail-on danger
bundle exec gemxray scan --only unused --severity warning
```

### `clean`

`clean` runs the same analysis pipeline as `scan`, then edits the Gemfile based on cleanup-candidate results.

Behavior:

- Without `--auto-fix`, it shows the findings of each cleanup candidate and prompts once: `Remove <gem> (<severity>)? [y/N/a/q]:`. `a` removes this gem and all that follow, and `q` keeps them.
- A redundant gem is kept when the gem that brings it in is removed in the same run. `pr` follows the same rule.
- A `group`, `platforms`, `source`, or similar block that becomes empty is removed as well.
- Entries in files that the Gemfile loads with `eval_gemfile` are edited as well, unless the file is outside of the project or has a lockfile of its own.
- Only `y` and `yes` remove the gem. Any other answer skips it.
- It edits the full detected source range, so multiline gem declarations are removed as a unit.
- It writes a backup file at `Gemfile.bak` before saving changes.
- If nothing is selected, it prints `No removable gems were selected.` and exits with status `0`.

Command-specific options:

- `--auto-fix` -- Skips prompts and removes the gems whose `unused`, `redundant`, or `version` finding is itself `danger`. A vulnerability or license violation never causes a removal.
- `--dry-run` -- Does not write the Gemfile. Instead, it prints the selected candidates and a preview hunk showing the lines that would be removed or replaced.
- `--comment` -- Replaces each removed gem entry with a comment such as `# Removed by gemxray: ...` instead of deleting the lines outright.
- `--bundle`, `--no-bundle` -- After a real edit, `--bundle` runs `bundle install` in the target project. It is skipped automatically during `--dry-run` and when no gems were actually removed.

```bash
bundle exec gemxray clean
bundle exec gemxray clean --auto-fix --severity danger
bundle exec gemxray clean --dry-run --comment
```

### `pr`

`pr` runs the same analysis pipeline as `scan`, edits the Gemfile, commits the changes on a new branch, pushes the branch, and opens a GitHub pull request.

Behavior:

- It leaves out candidates with the severity `info`, such as redundant gems that your project uses directly, and prints their names.
- It fails if no cleanup candidates remain after filters are applied.
- It requires the target project to be inside a git repository with a clean worktree before it starts.
- It switches to `github.base_branch`, creates a cleanup branch, edits the Gemfile, commits the change, optionally refreshes `Gemfile.lock`, pushes the branch, and opens a PR.
- It tries `gh pr create` first. If `gh` fails, it falls back to the GitHub API when `GH_TOKEN` or `GITHUB_TOKEN` is set. Labels that the repository does not have are left out with a warning.
- The PR body includes removed gems, detection reasons, and a short checklist.
- It returns to the branch you were on. When a step fails before the push, it also deletes the cleanup branch.

Command-specific options:

- `--per-gem` -- Creates one branch and one pull request per cleanup candidate instead of grouping everything into a single cleanup PR.
- `--comment` -- Leaves comments in the Gemfile instead of deleting lines, using the same replacement behavior as `clean --comment`.
- `--bundle`, `--no-bundle` -- Controls whether `pr` runs `bundle install` before committing. The default is `--bundle` (from `github.bundle_install: true`).

```bash
bundle exec gemxray pr
bundle exec gemxray pr --per-gem --no-bundle
bundle exec gemxray pr --only unused --severity danger
```

### `why`

`why GEM` shows where your code uses a gem and which gems need it. If nothing uses it, you see what `unused` reports. It also accepts gems that are only installed because others need them, and shows what is left in the code of a gem that you have removed. Add `--format json` or `--format yaml` for scripts.

```bash
bundle exec gemxray why redis
```

### `licenses`

`licenses` shows the license of every gem declared in the Gemfile. With `--all`, it also shows the gems that others depend on. `--format cyclonedx` writes a software bill of materials (SBOM) with all gems of the lockfile.

Behavior:

- It parses the Gemfile and fetches license metadata for each gem, first from the locally installed gemspec and then from the RubyGems API as a fallback. If neither declares a license, it recognizes the MIT, Apache-2.0, BSD, ISC, MPL-2.0, and WTFPL texts in the license file of the gem. It shows the version in `Gemfile.lock`, and does not look up gems from other sources on RubyGems.org.
- With `--format terminal` (default), it prints a human-readable table with gem name, version, and license(s).
- With `--format json` or `--format yaml`, it prints machine-readable output including source and homepage.
- Gems with no license metadata are shown as `(unknown)`.

```bash
bundle exec gemxray licenses
bundle exec gemxray licenses --all
bundle exec gemxray licenses --format json
bundle exec gemxray licenses --all --format csv > licenses.csv
bundle exec gemxray licenses --format cyclonedx > bom.json
bundle exec gemxray licenses --gemfile path/to/Gemfile
```

### `init`

`init` writes a starter `.gemxray.yml` into the current working directory. Its settings are comments, so nothing changes until you remove a `#`.

- It does not read `--config`; it always writes `.gemxray.yml` in the directory where you run the command.
- If the file already exists, the command fails unless you pass `--force`.

```bash
bundle exec gemxray init
bundle exec gemxray init --force
```

### `version`

Prints the installed gemxray version and exits with status `0`.

```bash
bundle exec gemxray version
```

### `help`

Prints the top-level command summary and exits with status `0`.

```bash
bundle exec gemxray help
bundle exec gemxray --help
bundle exec gemxray scan --help
```

## Severity

| Level | Meaning | Auto-fix target |
| --- | --- | --- |
| `danger` | High-confidence removal candidate, license violation, known vulnerability, yanked gem version, or unknown license (when `deny_unknown` is enabled). | Only when the `unused`, `redundant`, or `version` finding is `danger` |
| `warning` | Likely removable, archived repository, unmaintained repository, deprecated gem, or unknown license. Worth a quick review. | No |
| `info` | Informative hint (entries that limit the version of another gem's dependency, or redundant gems that your project uses directly). | No |

## Configuration

`gemxray` reads `.gemxray.yml` or `.gemxray.yaml` from the working directory, or else from the directory of the Gemfile, unless you pass `--config PATH`.

The effective config is built in this order:

1. Built-in defaults
2. `.gemxray.yml`
3. CLI options for the current run

Later scalar values override earlier ones. Array values (`scan_dirs`, `whitelist`, `github.labels`, `github.reviewers`) are merged and deduplicated.

```yaml
version: 1

ci: false
ci_fail_on: warning

scan_dirs:
  - vendor/engines

redundant_depth: 2

cache_ttl: 86400

overrides:
  rqrcode:
    ignore: [unused]

github:
  base_branch: main
  labels:
    - dependencies
    - cleanup
  reviewers: []
  per_gem: false
  bundle_install: true

license:
  enabled: true
  allowed:
    - MIT
    - Apache-2.0
    - BSD-2-Clause
    - BSD-3-Clause
    - ISC
    - Ruby
  deny_unknown: false

archive:
  enabled: true
  github_token_env: GITHUB_TOKEN

security:
  enabled: true
  advisory_db_path:

deprecated:
  enabled: true
  check_readme: true

unmaintained:
  enabled: true
  threshold_days: 730
  github_token_env: GITHUB_TOKEN
  overrides: {}
```

### Top-level fields

| Field | Default | Description |
| --- | --- | --- |
| `version` | `1` | Schema marker for future compatibility. Currently accepted but does not change behavior. |
| `gemfile_path` | `Gemfile` or `gems.rb` | Path to the target Gemfile. Expanded from the current working directory. In a Git repository, the default is also looked up in the directories above. |
| `format` | `terminal` | Output format for `scan`. Accepted: `terminal`, `json`, `yaml`, `markdown`, `github`, `sarif`, `gitlab`, `junit`, `overrides`. |
| `only` | all | Restricts analysis to listed analyzers: `unused`, `redundant`, `version`, `missing`, `license`, `archive`, `security`, `deprecated`, `unmaintained`. |
| `except` | `[]` | Analyzers to leave out. Accepts the same names as `only`. |
| `ruby_version` | detected | Ruby version to check against. By default it comes from the `Gemfile`, `.ruby-version`, `.tool-versions`, `mise.toml`, `Gemfile.lock`, or a `Dockerfile`, and otherwise from the Ruby that runs gemxray. |
| `rails_version` | detected | Rails version to check against. By default it comes from `Gemfile.lock` or `Gemfile`. |
| `severity` | `info` | Minimum severity kept in the report. Also limits what `clean`, `pr`, and `scan --ci` can act on. |
| `ci` | `false` | Enables CI-style exit codes for `scan`. |
| `ci_fail_on` | `warning` | Minimum severity that makes `scan --ci` exit with status `1`. |
| `strict` | `false` | Makes `scan --ci` also exit with status `1` when a warning says that the scan is incomplete. |
| `auto_fix` | `false` | When `true`, `clean` removes cleanup-candidate `danger` findings without prompting. |
| `dry_run` | `false` | When `true`, `clean` previews changes without writing the Gemfile. |
| `comment` | `false` | When `true`, gem entries are replaced with comments instead of being deleted. |
| `bundle_install` | `false` | When `true`, `clean` runs `bundle install` after editing. Does not affect `pr`. |
| `whitelist` | `[]` | Gem names to skip completely. |
| `scan_dirs` | `[]` | The whole project is scanned except for hidden directories other than those of CI services such as `.github`, `node_modules`, `vendor` and `tmp` outside of `app` and `lib`, and the top-level `coverage`, `log`, `public`, and `storage`. List directories here to scan them nevertheless, for example `vendor/engines`. |
| `redundant_depth` | `2` | Maximum dependency depth for the `redundant` analyzer in `Gemfile.lock`. |
| `cache_ttl` | `86400` | Seconds to keep RubyGems, GitHub, and advisory data under `~/.gemxray/cache`. Set to `0` to disable the cache. New advisories are looked for every hour. |
| `overrides` | `{}` | Per-gem overrides keyed by gem name. |

Only `unused`, `redundant`, and `version` findings make a gem a cleanup candidate for `clean` and `pr`. The other analyzers describe gems that are still in use, so `clean` and `pr` do not run them. Update the affected gem, update the parent dependency that brings it in, replace it with a maintained alternative, or remove it manually if it is also unused.

### Comments in the Gemfile

Instead of an override, you can write the analyzers to ignore next to the gem, with an optional reason after `--`:

```ruby
gem "puma" # gemxray:ignore unused, redundant -- systemd starts it
```

### Override fields

`overrides.<gem>.ignore` accepts a list of analyzers, for example `[unused]`. Their findings are left out for this gem while the other analyzers still apply. Prefer it to `whitelist` and `severity: ignore`, which also hide vulnerabilities. gemxray then only prints a warning, unless you add `ignore: [security]`.

`overrides.<gem>.severity` accepts `ignore`, `info`, `warning`, or `danger`.

- `ignore` skips the gem before analysis (no finding is produced).
- `info`, `warning`, `danger` force the final reported severity after analyzers run.

### GitHub fields

| Field | Default | Description |
| --- | --- | --- |
| `github.base_branch` | detected | Base branch that `pr` checks out before creating the cleanup branch. Without it, `pr` uses the default branch of `origin`. |
| `github.labels` | `["dependencies", "cleanup"]` | Labels applied to created PRs. Custom labels are added to defaults (arrays are merged). |
| `github.reviewers` | `[]` | Reviewers requested on created PRs. |
| `github.per_gem` | `false` | When `true`, `pr` creates one branch and one PR per gem. |
| `github.bundle_install` | `true` | Controls whether `pr` runs `bundle install` before committing. |

### License fields

The `license` analyzer runs by default. Disable it with `--except license` or set `license.enabled: false` in config.

| Field | Default | Description |
| --- | --- | --- |
| `license.enabled` | `true` | Include the `license` analyzer in default scans. |
| `license.allowed` | `[]` | SPDX identifiers or license names that are permitted. Matching is case-insensitive and uses fingerprint normalization (e.g. `"The MIT License"` matches `"MIT"`). When empty, only unknown-license detection applies. |
| `license.deny_unknown` | `false` | When `true`, gems with no license metadata are reported as `danger` instead of `warning`. |
| `license.dependencies` | `false` | When `true`, the gems that others depend on are checked as well. This needs a lockfile. |

### Archive fields

The `archive` analyzer runs by default. Disable it with `--except archive` or set `archive.enabled: false` in config.

| Field | Default | Description |
| --- | --- | --- |
| `archive.enabled` | `true` | Include the `archive` analyzer in default scans. |
| `archive.github_token_env` | `GITHUB_TOKEN` | Name of the environment variable containing a GitHub personal access token. The token is used to query the GitHub API for repository archive status. `GH_TOKEN` is used when `GITHUB_TOKEN` is not set. Without a token, GitHub allows 60 requests per hour, which is too few for a large Gemfile. |
| `archive.overrides` | `{}` | Manual gem-to-repository mappings (`gem_name: "owner/repo"`) for gems whose metadata does not point to the correct GitHub repository. |

### Security fields

The `security` analyzer runs by default. Disable it with `--except security` or set `security.enabled: false` in config.

| Field | Default | Description |
| --- | --- | --- |
| `security.enabled` | `true` | Include the `security` analyzer in default scans. |
| `security.danger_cvss` | empty | Lowest CVSS score that makes a vulnerability a `danger`, such as `7.0`. Lower scores become a `warning`, and vulnerabilities without a score stay `danger`. |
| `security.advisory_db_path` | empty | Optional path to a local `ruby-advisory-db` checkout, relative to the project. When omitted, gemxray downloads `rubysec/ruby-advisory-db` from GitHub as a single archive. No token is needed. |
| `security.ignore` | `[]` | Advisory identifiers to leave out, such as `CVE-2020-8161` or `GHSA-xxxx-xxxx-xxxx`. |

### Deprecated fields

The `deprecated` analyzer runs by default. Disable it with `--except deprecated` or set `deprecated.enabled: false` in config.

| Field | Default | Description |
| --- | --- | --- |
| `deprecated.enabled` | `true` | Include the `deprecated` analyzer in default scans. |
| `deprecated.check_readme` | `true` | Fetch GitHub README files referenced by RubyGems metadata and flag the gem when the README announces the end of the project, such as `This gem is deprecated`. |

### Unmaintained fields

The `unmaintained` analyzer runs by default. Disable it with `--except unmaintained` or set `unmaintained.enabled: false` in config.

| Field | Default | Description |
| --- | --- | --- |
| `unmaintained.enabled` | `true` | Include the `unmaintained` analyzer in default scans. |
| `unmaintained.threshold_days` | `730` | Minimum inactivity period before a repository is reported. The analyzer compares this against the newest GitHub repository push time and latest release publish time. |
| `unmaintained.github_token_env` | `GITHUB_TOKEN` | Name of the environment variable containing a GitHub personal access token. `GH_TOKEN` is used when `GITHUB_TOKEN` is not set. Without a token, GitHub allows 60 requests per hour, which is too few for a large Gemfile. |
| `unmaintained.overrides` | `{}` | Manual gem-to-repository mappings (`gem_name: "owner/repo"`) for gems whose metadata does not point to the correct GitHub repository. |

## Development

```bash
bundle install
bundle exec rspec
```

Run the executable locally:

```bash
ruby exe/gemxray scan --format terminal
```

## Contributing

Bug reports and pull requests are welcome on [GitHub](https://github.com/ydah/gemxray).

## License

The gem is available as open source under the terms of the [MIT License](https://opensource.org/licenses/MIT).
