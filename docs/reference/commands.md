---
title: Commands
description: Every command with its options, behavior, and exit status.
order: 3
---

`gemxray` without a command runs `gemxray scan`. Add `--help` to a command to see its options.

* TOC
{:toc}

## scan

Analyzes the project and prints a report. It changes no files.

```console
$ gemxray scan
$ gemxray scan --only unused --severity danger
$ gemxray scan --format json --ci --fail-on danger
```

| Option | Description |
| --- | --- |
| `-f`, `--format FORMAT` | `terminal` (default), `json`, `yaml`, `markdown`, `github`, `sarif`, `gitlab`, `junit`, or `overrides`. See [Output formats](../output/). |
| `--ci` | Exit with status 1 when a finding reaches the `--fail-on` level. |
| `--fail-on LEVEL` | Lowest severity that fails a `--ci` run: `info`, `warning` (default), or `danger`. |
| `--strict` | Fail a `--ci` run also when gemxray prints a warning, for example because it could not download the advisories. |
| `--since REF` | Report only findings about gems or code that changed since this Git revision, such as `origin/main`. See [Check only what a pull request changes](../ci/#check-only-what-a-pull-request-changes). |

All [shared options](#shared-options) work too.

## clean

Removes entries from the Gemfile. It considers only `unused`, `redundant`, and `version` findings, because the other analyzers describe gems that you still use.

A comment above an entry goes with it, unless the comment also describes entries that stay. Blocks that become empty go too.

```console
$ gemxray clean
$ gemxray clean --dry-run
$ gemxray clean --auto-fix --bundle
```

| Option | Description |
| --- | --- |
| `--dry-run` | Print the lines that would change. Write nothing. |
| `--auto-fix` | Remove gems without asking, but only those with a `danger` cleanup finding. See [Severity and cleanup](../severity/#automatic-removal). |
| `--comment` | Replace each entry with a comment that gives the reason. |
| `--bundle`, `--no-bundle` | Run `bundle install` after the edit, or not. The default is not to run it. |

All [shared options](#shared-options) work too.

What to expect:

- gemxray asks about each gem. `y` removes it. `a` removes it and all gems that follow, without more questions. `q` keeps it and all gems that follow, but still removes those that you chose before. Any other answer keeps the gem.
- The original file is saved as `Gemfile.bak`.
- Without `--bundle`, the lockfile stays as it is. Run `bundle install` before you commit.
- An entry that spans several lines is removed as a whole. A `group`, a condition, or a similar block that becomes empty goes with it.
- Entries in files that the Gemfile loads with `eval_gemfile` are edited too, if the file is inside the project and has no lockfile of its own.
- An entry stays when its removal would change another gem, for example because it also sets a variable, or when other code shares its line, as in `if ENV["CI"] then gem "simplecov" end`. gemxray prints `Skipped:` with the name.
- A redundant gem stays when you also remove the gem that installs it. gemxray prints `Kept:` with the reason.

## pr

Removes the reported entries on a new branch and opens a pull request on GitHub.

```console
$ gemxray pr
$ gemxray pr --per-gem
$ gemxray pr --only unused --severity danger
```

| Option | Description |
| --- | --- |
| `--per-gem` | Open one pull request for each gem. |
| `--comment` | Replace each entry with a comment that gives the reason. |
| `--bundle`, `--no-bundle` | Run `bundle install` and commit the lockfile, or not. The default is to run it. |

All [shared options](#shared-options) work too.

> `pr` does not ask before it removes a gem, and it includes `warning` findings. It leaves out `info` findings, because these entries are probably there on purpose. Run `gemxray clean --dry-run` with the same filters first, or limit the run with `--severity danger`.

You can run `pr` on a schedule. It does not repeat a cleanup while the branch of an earlier run is still on `origin`. After you close a pull request without merging it, delete its branch, or keep the gem with an [override](../configuration/#silence-a-finding).

Before you start, commit or stash your changes. The command stops if the worktree is not clean.

It then does the following:

1. Switches to the base branch. This is `github.base_branch`, or the default branch of `origin`.
2. Creates a branch such as `gemxray/cleanup-20260401`.
3. Edits the Gemfile and commits it. With `--bundle`, it commits the updated lockfile separately.
4. Pushes the branch and opens the pull request with the `gh` command.
5. Returns to the branch you were on.

If `gh` fails, gemxray uses the GitHub API with the token in `GH_TOKEN` or `GITHUB_TOKEN`. If a step fails before the push, gemxray deletes the new branch. Labels and reviewers come from the [`github` settings](../configuration/#github).

## why

Shows what uses a gem and which gems need it. Run it before you remove a gem, or to find out why `unused` does not report it.

```console
$ gemxray why redis
redis is declared in Gemfile:8
Used by the code:
  config/initializers/sidekiq.rb:4: config.redis = { url: ENV["REDIS_URL"] }
Needed by: redis-actionpack (>= 4, < 6), sidekiq (>= 4.5.0, < 5)
```

- The places are those that count for the [`unused`](../analyzers/#unused) analyzer, so both always agree. It shows the first line in each file, for up to 10 files. Files outside of tests come first.
- If nothing uses the gem, or only development needs it although production installs it, you see the finding that `unused` reports for it.
- Gems that are only installed because others need them work as well. The first line then shows what installs them.
- `Needed by` lists the gems in the lockfile that depend on it.
- For a gem that is not in the bundle, such as one that you have just removed, you see what the code still seems to use of it. Without any such place, the command fails.

`why` hides the values in `.env*` files, and the user name and password in URLs.

With `--format json`, scripts can read the answer. `in_bundle` tells whether the gem is installed, `usages` has the places in the code, `reason` tells why the gem counts as used without any, `finding` is what `unused` reports, and `needed_by` lists all gems that depend on it. This prints only the places:

```console
$ gemxray why redis --format json | jq -r '.usages[] | "\(.path):\(.line)"'
```

| Option | Description |
| --- | --- |
| `-f`, `--format FORMAT` | `terminal` (default), `json`, or `yaml`. |
| `-g`, `--gemfile PATH` | Gemfile to read. |
| `--config PATH` | Settings file to use. |
| `--no-cache` | Ignore cached responses. |

## licenses

Lists the version and license of every gem in the Gemfile.

```console
$ gemxray licenses
Gem          Version  License(s)
-----------  -------  --------------------
faraday      2.17.0   MIT
pg           1.7.1    BSD-2-Clause
puma         8.2.0    BSD-3-Clause
```

A gem without license information shows `(unknown)`. Add `--all` to include the gems that others depend on. To check licenses against a list, use the [`license` analyzer](../analyzers/#license).

| Option | Description |
| --- | --- |
| `-a`, `--all` | Include the gems that others depend on. This needs a lockfile. |
| `-f`, `--format FORMAT` | `terminal` (default), `json`, `yaml`, `csv` for a spreadsheet, or `cyclonedx` for a [software bill of materials](#software-bill-of-materials). `json`, `yaml`, and `csv` add the homepage and where the license was found. |
| `-g`, `--gemfile PATH` | Gemfile to read. |
| `--config PATH` | Settings file to use. |
| `--no-cache` | Ignore cached responses. |

### Software bill of materials

Customers and security teams may ask for a list of everything that your application contains. `--format cyclonedx` writes it as [CycloneDX](https://cyclonedx.org/) 1.6 in JSON, which tools such as Dependency-Track read:

```console
$ gemxray licenses --format cyclonedx > bom.json
```

It always has all gems of the lockfile, with their versions, licenses, homepages, and dependencies on each other, so it needs a lockfile. If the lockfile has `CHECKSUMS`, the list also has the SHA-256 of each gem, except for gems with builds for single platforms. Gems that only `development` and `test` need have the scope `excluded`, and the others `required`. Gems from GitHub point to the repository and the commit. Gems from private servers have no package URL, so that no tool takes them for gems with the same name on RubyGems.org. Ruby itself and libraries of the system are not in the list.

## init

Writes a starter `.gemxray.yml` to the current directory. It stops if the file exists.

| Option | Description |
| --- | --- |
| `--force` | Overwrite an existing file. |

The settings in it are comments, so nothing changes until you [remove a `#`](../configuration/#starter-file).

## version

Prints the version of gemxray.

## help

Prints the list of commands. `--help` and `-h` do the same. `gemxray help scan` prints the options of `scan`, as `gemxray scan --help` does.

## Shared options

`scan`, `clean`, and `pr` accept these options. A filter also limits what `clean` and `pr` can remove.

| Option | Description |
| --- | --- |
| `-g`, `--gemfile PATH` | Gemfile to analyze. Its directory becomes the project directory, so gemxray only reads the code in it. For `gemfiles/*.gemfile`, as Appraisal creates them, it is the directory above `gemfiles`, if that has a `Gemfile`, a gemspec, an `Appraisals` file, or the Git repository. The default is `Gemfile`, or `gems.rb` if there is no `Gemfile`. In a Git repository, gemxray also looks in the directories above the current one. gemxray ignores `BUNDLE_GEMFILE`, because that often names the Gemfile with your tools. |
| `--config PATH` | Settings file to use instead of `.gemxray.yml` in the current directory or next to the Gemfile. |
| `--only LIST` | Run only these [analyzers](../analyzers/), separated by commas. This also runs an analyzer that the settings turn off. |
| `--except LIST` | Run all analyzers but these. |
| `--severity LEVEL` | Leave out findings below `info`, `warning`, or `danger`. |
| `--ruby VERSION` | Check against this Ruby version instead of the one that the project uses. |
| `--rails VERSION` | Check against this Rails version instead of the one that the project uses. |
| `--no-cache` | Ignore cached responses and vulnerability data. |
| `-h`, `--help` | Print the options of the command. |

`clean` and `pr` also accept `--format`, `--ci`, `--fail-on`, and `--strict`, but these have no effect there.

### Before a Ruby or Rails upgrade

`--ruby` and `--rails` tell what a new version changes for your Gemfile. Give either of them, or both:

```console
$ gemxray scan --only version,missing --ruby 4.0 --rails 8.0
```

1. Update the gems whose finding says `you can update it before the upgrade`. If several of them need no other change, the end of the report has one command for all of them. Run your tests with the current version of Ruby and Rails.
2. Add the gems that `missing` lists, or update the gems that need them. The new Ruby version no longer ships them, or only bundles them as gems.
3. Look for a replacement for gems that have `No newer version`, unless the finding says to remove them. They hold up the upgrade. For gems that have `No build`, wait for one or compile the source.
4. Upgrade Ruby or Rails together with the gems whose finding says `update it as part of the upgrade`. Change the limits in the Gemfile that the finding of `rails` names.
5. Remove the entries that `version` calls unnecessary with the new version.

If your project keeps the new versions in a `Gemfile.next`, check that as well with `gemxray scan --gemfile Gemfile.next`. It can be a link to the Gemfile.

gemxray looks at one gem at a time. Run `bundle lock` after you edit the Gemfile to see whether all versions fit together.

The findings rely on the versions that each gem declares. A gem without an upper limit can still fail with a new version, so your tests have the last word.

## Exit status

| Status | Meaning |
| --- | --- |
| 0 | The command finished. Without `--ci`, this includes scans with findings. |
| 1 | A `--ci` scan found something at or above the `--fail-on` level, `--strict` turned a warning into a failure, or the command failed. Errors are printed to standard error. |
| 130 | You interrupted the command with Ctrl-C. |
