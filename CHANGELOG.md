# Changelog

## Unreleased

- Add `security` analyzer that reports locked gem versions with known ruby-advisory-db vulnerabilities. The database is downloaded as a single archive, so it needs no GitHub token.
- Add `deprecated` analyzer that reports yanked versions and gems whose post-install message or README announces a deprecation.
- Add `unmaintained` analyzer that reports gems without recent commits or releases on GitHub.
- Add `missing` analyzer that reports code requiring a gem that Ruby only bundles, such as `csv` since Ruby 3.4, while the bundle does not contain it.
- Add `--ruby VERSION` option and `ruby_version` setting to check a project against another Ruby version before an upgrade. The version is also read from `.ruby-version` and `.tool-versions`.
- Add `--except` option and `except` setting to leave out analyzers. Unknown analyzer names are reported as errors, and `--only` replaces the selection of the config file.
- Add `overrides.<gem>.ignore` to silence single analyzers for a gem without hiding its vulnerabilities, and `security.ignore` to leave out single advisories.
- `security` suggests the lowest version that fixes all known vulnerabilities of a gem instead of listing the requirements of each advisory.
- The terminal output shows suggestions such as the version to update to. License and archive findings no longer suggest removing the entry.
- `license` leaves out gems from a local `path`.
- `security` shows which Gemfile entry installs a vulnerable indirect dependency.
- Findings point to files loaded with `eval_gemfile` and to every duplicate entry. `clean` and `pr` edit all of them, except files outside of the project. The terminal output shows the locations, and JSON and YAML contain `gemfile_path`.
- Support `gems.rb` and `gems.locked`.
- Add `--format github` to show findings as GitHub Actions annotations.
- Add `cache_ttl` setting and `--no-cache` option for RubyGems, GitHub, and advisory data.
- Report failed lookups as warnings on standard error and in JSON and YAML output instead of presenting incomplete results as clean.
- Download locked gem versions directly instead of searching the index of all gems, which makes the first scan of a large project several times faster. One failed download no longer stops the others, and gems that could not be downloaded are named in a warning.
- Look up the versions of single gems for projects without a lockfile, and reuse packages that were unpacked before. A scan takes about a tenth of the CPU time.
- Look gems up concurrently over reused connections, and keep responses for a day.
- `clean` and `pr` only run the `unused`, `redundant`, and `version` analyzers. License and archive findings no longer make a gem a cleanup candidate.
- `clean --auto-fix` only removes a gem when the removal finding itself is `danger`.
- Fix `unused` reporting gems that are used through namespaced constants, executables, config files, database adapters, or files whose names differ from the gem name.
- `unused` scans the whole project instead of a fixed list of directories, so gems used in places such as `plugins/` or the components of a monorepo are recognized. `scan_dirs` is only needed for directories that are left out, such as `vendor/engines`.
- `unused` recognizes declarations that a gem adds to other classes, such as `has_closure_tree` or `counter_culture`, and adapters in templates such as `config/database.yml.mysql`.
- `unused` only warns about gems that another gem requires without declaring the dependency, such as `daemons` for `delayed_job`, and names that gem. Dependencies of gemspecs in the project count as well.
- `unused` only warns about gems that register themselves with another library, such as `gmail_xoauth` with `Net::IMAP`.
- `missing` leaves out scripts with a shebang, which may run without Bundler.
- `unused` recognizes gems like `kaminari` through the components they bundle, and only warns about gems that ship with Ruby, because other gems may need them.
- `unused` reports gems that cannot be inspected, extend other code, or plug into another gem as `warning` instead of `danger`.
- Fix `version` recommending the removal of bundled gems, which Bundler only loads when the Gemfile lists them. The gem lists now ship with gemxray, so no download is needed.
- `version` knows more gems whose features are built into Rails.
- Fix `redundant` relying on parents that are installed only in other groups, and ignoring entries with several version constraints.
- `licenses` looks gems up concurrently, reports the license of the locked version instead of the latest one, and warns about failed lookups.
- Gems from private sources are no longer looked up on RubyGems.org, where the same name may belong to another gem.
- Fix `clean` and `pr` removing a redundant gem together with the gem that brings it in.
- `redundant` points out gems that the code uses but that nothing seems to load once the Gemfile entry, and with it `Bundler.require`, is gone.
- `clean` shows the findings before it asks, and removes blocks that become empty.
- Fix GitHub lookups for renamed repositories, repository names that contain dots, and `owner/repo` overrides.
- `pr` uses the default branch of `origin` unless `github.base_branch` is set, and returns to the branch you were on, also after a failure.
- `pr` no longer fails when the repository does not have the configured labels, lists only gems that were actually removed, names the gem in the title, and goes on with the other gems when one of them fails with `--per-gem`.
- Fix `bundle install` running for the default Gemfile when `--gemfile` names another one.
- Fix the GitHub API fallback of `pr` when `gh` is not installed.
- Fix `clean` and `pr` removing the wrong entry when the Gemfile declares a gem in several branches of a condition. All of them are removed now.
- Fix removal of entries written as `gem("name")`.
- Unknown commands, missing or malformed config files, and a missing Gemfile are reported as errors. Unknown settings are reported as warnings.

## 0.3.0 (2026-04-17)

- Add `license` analyzer that checks gem licenses against a configurable allowed list. Unknown licenses are reported as `warning` by default, or `danger` when `license.deny_unknown` is enabled. License matching uses fingerprint normalization for flexible comparison (e.g. "The MIT License" matches "MIT").
- Add `archive` analyzer that detects gems whose GitHub source repository has been archived. Uses the GitHub API with configurable token via `archive.github_token_env`.
- Add `licenses` command to list all gem licenses in table, JSON, or YAML format.
- Both new analyzers run by default and can be disabled via `enabled: false` in config or excluded with `--only`.

## 0.2.0 (2026-04-06)

- Add `--fail-on` option and `ci_fail_on` config field to control the minimum severity that causes `scan --ci` to exit with status 1. Previously, any finding triggered a failure; now only findings at or above the specified level do. The default is `warning`.

## 0.1.0 (2026-03-27)

- Initial release.