---
title: Configuration
description: Every setting in .gemxray.yml, with its default.
order: 6
---

gemxray reads `.gemxray.yml` or `.gemxray.yaml` from the current directory, or else from the directory of the Gemfile. Use `--config PATH` for another file. You only need to write down what differs from the defaults.

* TOC
{:toc}

## How settings combine

Options on the command line override the file, and the file overrides the defaults. Lists are different. Their values are added together, so `whitelist` or `github.labels` in the file extend the default list.

`--only` replaces both `only` and `except` from the file.

gemxray warns about a setting that it does not know, so watch for typing errors on standard error.

## Starter file

`gemxray init` writes a file with common settings as comments. Remove the `#` in front of the ones that you want to change. Until then, gemxray behaves as without the file.

## Silence a finding

| Goal | Setting |
| --- | --- |
| Keep one gem that looks unused | `# gemxray:ignore unused` in the Gemfile or gemspec, or `overrides.<gem>.ignore: [unused]` |
| Accept one vulnerability | `security.ignore: [CVE-2020-8161]` |
| Lower the severity of less serious vulnerabilities | `security.danger_cvss: 7.0` |
| Lower the severity for one gem | `overrides.<gem>.severity: info` |
| Skip one gem in every analyzer | `whitelist: [<gem>]` |
| Turn off an analyzer | `except: [<analyzer>]` |

A comment in the Gemfile or in the gemspec of your project keeps the reason next to the gem and disappears together with it. Write it on the line of the gem, with the names of one or more [analyzers](../analyzers/). You can add a reason after `--`. If several gems share the line, the comment applies to all of them. A comment without effect, such as one above the gem, causes a warning:

```ruby
gem "puma" # gemxray:ignore unused -- systemd starts it
gem "rack", "~> 2.2" # gemxray:ignore redundant, unmaintained
```

All other settings go into `.gemxray.yml`. Prefer the first two. A gem on the `whitelist` is skipped completely, and gemxray only prints a warning if it has known vulnerabilities. To accept those as well, add `overrides.<gem>.ignore: [security]`.

```yaml
overrides:
  rqrcode:
    ignore: [unused]
  sidekiq:
    severity: info

security:
  ignore:
    - CVE-2020-8161
```

## Scan

| Setting | Default | Description |
| --- | --- | --- |
| `gemfile_path` | `Gemfile` or `gems.rb` | Gemfile to analyze. |
| `ruby_version` | detected | Ruby version to check against, such as `"3.4"`. |
| `rails_version` | detected | Rails version to check against, such as `"8.0"`. |
| `only` | all | Analyzers to run. |
| `except` | `[]` | Analyzers to leave out. |
| `severity` | `info` | Lowest severity to report. `clean` and `pr` also ignore anything below it. |
| `whitelist` | `[]` | Gems to skip completely. |
| `overrides` | `{}` | Settings for single gems: `ignore` takes a list of analyzers, `severity` takes `info`, `warning`, `danger`, or `ignore`. |
| `scan_dirs` | `[]` | Directories to scan although they are normally left out, such as `vendor/engines`. |
| `redundant_depth` | `2` | How many levels of dependencies the `redundant` analyzer follows. |
| `cache_ttl` | `86400` | Seconds to keep downloaded data in `~/.gemxray/cache`. `0` turns the cache off. gemxray looks for new vulnerabilities every hour. |
| `version` | `1` | Version of the file format. It has no effect today. |

gemxray scans the whole project except for hidden directories, `node_modules`, `vendor`, and `tmp`. The directories of CI services, such as `.github`, are scanned. In `app` and `lib`, `vendor` and `tmp` are scanned, because they belong to your code. At the top of the project, it also leaves out `coverage`, `log`, `public`, and `storage`.

## Report and CI

| Setting | Default | Description |
| --- | --- | --- |
| `format` | `terminal` | `terminal`, `json`, `yaml`, `markdown`, `github`, `sarif`, `gitlab`, `junit`, or `overrides`. |
| `ci` | `false` | Same as `--ci`. |
| `ci_fail_on` | `warning` | Same as `--fail-on`. |
| `strict` | `false` | Same as `--strict`. |

## Clean

| Setting | Default | Description |
| --- | --- | --- |
| `auto_fix` | `false` | Same as `--auto-fix`. |
| `dry_run` | `false` | Same as `--dry-run`. |
| `comment` | `false` | Same as `--comment`. Also applies to `pr`. |
| `bundle_install` | `false` | Same as `--bundle` for `clean`. For `pr`, use `github.bundle_install`. |

## GitHub

Settings for the `pr` command, under `github`.

| Setting | Default | Description |
| --- | --- | --- |
| `base_branch` | detected | Branch to start from. The default is the default branch of `origin`. |
| `labels` | `[dependencies, cleanup]` | Labels for the pull request. Your labels are added to these two. Labels that the repository lacks are left out with a warning. |
| `reviewers` | `[]` | Reviewers to request. |
| `per_gem` | `false` | Same as `--per-gem`. |
| `bundle_install` | `true` | Same as `--bundle` for `pr`. |

## Analyzer settings

Five analyzers have their own section. Each has an `enabled` setting, which is `true` by default. To turn off `unused`, `redundant`, `version`, or `missing`, use `except`.

### license

| Setting | Default | Description |
| --- | --- | --- |
| `enabled` | `true` | Run the analyzer. |
| `allowed` | `[]` | Licenses you accept. While the list is empty, only unknown licenses are reported. |
| `deny_unknown` | `false` | Report unknown licenses as `danger`. |
| `dependencies` | `false` | Also check the gems that others depend on. This needs a lockfile. |

### archive

| Setting | Default | Description |
| --- | --- | --- |
| `enabled` | `true` | Run the analyzer. |
| `github_token_env` | `GITHUB_TOKEN` | Environment variable that holds a GitHub token. With the default, `GH_TOKEN` works too. |
| `overrides` | `{}` | Repositories of gems that link to the wrong place, as `gem: owner/repo`. |

### security

| Setting | Default | Description |
| --- | --- | --- |
| `enabled` | `true` | Run the analyzer. |
| `advisory_db_path` | none | Local copy of [ruby-advisory-db](https://github.com/rubysec/ruby-advisory-db). Without it, gemxray downloads the database. A relative path starts from the directory of the project, as in `scan_dirs`, and `~` is your home directory. |
| `danger_cvss` | none | Lowest CVSS score that makes a vulnerability a `danger`, such as `7.0`. Lower scores become a `warning`. Vulnerabilities without a score stay `danger`. By default, all are `danger`. |
| `ignore` | `[]` | Identifiers of vulnerabilities to leave out, such as `CVE-2020-8161`, and release series that you keep without security fixes, such as `rails-7.0-eol`. |

### deprecated

| Setting | Default | Description |
| --- | --- | --- |
| `enabled` | `true` | Run the analyzer. |
| `check_readme` | `true` | Also look for a deprecation notice in the README. |

### unmaintained

| Setting | Default | Description |
| --- | --- | --- |
| `enabled` | `true` | Run the analyzer. |
| `threshold_days` | `730` | Days without a push or release before a gem is reported. |
| `github_token_env` | `GITHUB_TOKEN` | Environment variable that holds a GitHub token. With the default, `GH_TOKEN` works too. |
| `overrides` | `{}` | Repositories of gems that link to the wrong place, as `gem: owner/repo`. |

## Example

```yaml
except: [unmaintained]
ci_fail_on: danger

overrides:
  rqrcode:
    ignore: [unused]

license:
  allowed: [MIT, Apache-2.0, BSD-2-Clause, BSD-3-Clause, Ruby]

archive:
  overrides:
    some_gem: new-owner/some_gem
```
