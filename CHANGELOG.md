# Changelog

## Unreleased

- Add `--format sarif`, which GitHub code scanning and other tools can import.
- Add `licenses --all`, which includes the gems that others depend on. With the new setting `license.dependencies: true`, `scan` checks their licenses too and names the gem that brings them in.
- Scans after the first one take about a third less time. gemxray remembers what it found in the code of your gems and reads a gem again only after its files changed. Without a lockfile, it also remembers the latest versions for as long as `cache_ttl` says.
- `license` and `licenses` read the license file of a gem whose gemspec declares no license, and recognize the texts of MIT, Apache-2.0, BSD, and ISC. Before, gems such as `standard` counted as unknown.
- `redundant` reports gems that your project uses directly as `info` instead of `warning`, so they no longer fail `scan --ci` by default. Calls such as `respond_with` and files such as `.rubocop.yml` count as use, too.
- `unused` recognizes Puma plugins such as `plugin :statsd` for `puma-plugin-statsd`, `capybara` by feature and system specs, and `gmail_xoauth` by the name of its authentication method, OmniAuth strategies such as `provider :github`, session stores such as `session_store :redis_session_store`, `nested_form` by `nested_form_for`, `mocha` by `stubs`, `unidecoder` by `to_ascii`, `active_model_otp` by `has_one_time_password`, `active_median` by `median`, `json_translate` by `translates`, and `safely_block` by `safely`.
- `unused` and the other analyzers read files such as `Rakefile` and `Dangerfile` in every directory instead of only the top one. `clean --auto-fix` no longer removes gems that only such a file uses.
- `unused` recognizes database adapters in code, such as `establish_connection(adapter: "sqlite3")`, and in the `config/database.yml` of apps below the top directory, and `kaminari` by `page_entries_info` and `paginates_per`.
- `unused` reads Ruby scripts without an extension, such as `script/monitor` with `#!/usr/bin/env ruby`. `clean --auto-fix` no longer removes gems that only such a script requires.
- `unused` explains that `ssh_data` uses `ed25519` when it is installed. `clean --auto-fix` no longer removes it.
- `clean --auto-fix` no longer removes Markdown libraries such as `bluecloth` when YARD is installed, which uses the first one it finds.
- `clean --auto-fix` no longer removes database adapters such as `mysql2` when Active Record or Sequel is installed. `unused` also looks for them in files such as `config/docker/database.yml`.
- `unused` and `redundant` inspect gems from public GitHub repositories even when they are not installed, at the revision in the lockfile. Before, `unused` reported many of them although they are used.
- When `unused` could not inspect a gem, it now says that the gem may not be installed.
- `clean --auto-fix` no longer removes a gem when a Git submodule of the project is not checked out, because the code in it may use the gem.
- `missing` no longer reports `benchmark` for `require "benchmark/ips"`, which belongs to `benchmark-ips`.
- When `pr` pushed the branch but could not open the pull request, the error says how to go on.
- Projects with `source "https://gem.coop"` get the same results as with RubyGems.org, which it mirrors. Before, `license` reported every gem that is not installed, and `unused` could not inspect them.
- `--gemfile` accepts a Gemfile in another directory that reads files next to it, such as `ruby File.read(".ruby-version")`.

## 0.7.0 (2026-12-25)

- Add `scan --ci --strict`, which also fails when a warning says that the scan is incomplete, for example because the advisories could not be downloaded.
- `unused` recognizes gems by a call that carries their name, such as `attr_encrypted :token` for `attr_encrypted`.
- `unused` recognizes `azure-blob` in `config/storage.yml`, `charlock_holmes` by `detect_encoding`, `csv_shaper` by its templates, and `newrelic_rpm` by its configuration.
- `unused` explains that `net-ssh` uses `ed25519`, `bcrypt_pbkdf`, and `x25519` when they are installed. `clean --auto-fix` no longer removes them.
- `unused` recognizes the plugins of static sites: gems in `_config.yml` and in the `jekyll_plugins` and `nanoc` groups, and Middleman extensions and engines such as `activate :blog` and `set :markdown_engine, :redcarpet`.
- `clean --auto-fix` no longer removes gems that a part of another gem requires without declaring them, such as `w3c_validators` for `nanoc-checking`.
- `deprecated` quotes README notices without HTML tags.
- `clean --comment` keeps the line endings of a Gemfile with CRLF.

## 0.6.0 (2026-12-24)

- `scan --format github` adds a table with all findings to the job summary in GitHub Actions, where annotations are limited to 10 errors and 10 warnings.
- gemxray finds the gems in the bundle path of the project, such as `vendor/bundle`, without `bundle exec`. The same goes for gems that Bundler installed from Git. Before, it looked them up online, for example in GitHub Actions with `bundler-cache: true`.
- `unused` recognizes validators that a model names by their option. For example, `validates :contact, email: true` uses `email_validator`.
- `unused` recognizes variants of a library that are the only gem to install it, such as `dotenv-rails` for `dotenv` and `exiftool_vendored` for `exiftool`.
- `clean --auto-fix` no longer removes gems that patch another library through its singleton class, such as `openstreetmap-deadlock_retry`. `unused` now reports them as `warning` instead of `danger`.
- `clean --auto-fix` no longer removes an unused entry that points a dependency of another gem to a fork or limits its version. `unused` reports it as `warning` and names the other gem. Without a lockfile, every entry of that kind is a `warning`.
- `unused` recognizes `dynamic_form`, `goldiloader`, `magiclabs-userstamp`, `pretender`, `protective`, and `wkhtmltopdf-binary` by the code that relies on them. It also reads `.rspec_parallel`.
- `unused` no longer reports gems from a `path:` that the code uses. Without `bundle exec`, it could not look into them. `licenses` lists their licenses, too.
- `security` suggests a command that updates the vulnerable gem. When the Gemfile or another gem does not allow the fixed version, it names those requirements instead. The path to an indirect dependency starts outside the development and test groups if possible.
- gemxray stops with an error when the lockfile cannot be read, for example because of merge conflicts. Before, it went on without the lockfile, so `security` reported no vulnerabilities.
- `security` warns when there is no lockfile, because it can then only check gems with an exact version in the Gemfile.
- gemxray no longer crashes on a Gemfile with non-ASCII characters when no locale is set, as in many containers, or on a Gemfile with a syntax error.
- `scan --format github` also annotates warnings about the run, such as an advisory database that could not be downloaded.
- `pr` does not open another pull request for the same cleanup while the branch of an earlier run is still on `origin`.
- gemxray honors `https_proxy`. Before, it only considered `http_proxy`.
- `unmaintained` judges gems without a GitHub repository, or whose repository no longer exists, by their last release. Before, it skipped them.
- `missing` no longer reports `CGI.parse` and the like inside a string, such as a test fixture. It now finds them in interpolations such as `"#{CGI.parse(query)}"` and when written as `::CGI.parse`.
- gemxray no longer crashes on a Ruby file with an unknown encoding in its magic comment, such as `# encoding: utf8`.
- `deprecated` recognizes README notices that name the gem, such as "The `google-id-token` gem is deprecated", and those that call it retired or obsolete.
- `redundant` and `version` no longer report entries that take a gem from Git, a local directory, or another source, such as `gem "rails", github: "rails/rails"`. Without the entry, you would get the released version instead.
- `redundant` names the parent with the shortest path. It no longer asks you to add a `require` when another gem in the Gemfile loads the gem, as `doorkeeper-openid_connect` does with `doorkeeper`.
- `archive` and `unmaintained` no longer look up the repository that the gemspec of a `path:` gem names, because the code has moved into the project. An entry in `overrides` still counts.

## 0.5.3 (2026-12-24)

- `license` and `licenses` read the license of a gem that is installed from GitHub out of its gemspec, instead of calling it unknown.
- Without a GitHub token, `unmaintained` no longer asks GitHub about gems with a recent release, and `archive` starts with the gems whose last release is the oldest. The few requests that GitHub allows go to the gems that matter.
- `security` suggests a final release instead of its prerelease when the final release is out.
- An empty `GITHUB_TOKEN` counts as no token.

## 0.5.2 (2026-12-24)

- `unused` no longer reports `danger` for gems that Sprockets, Tilt, or MultiXML load by themselves, such as `babel-transpiler` and `redcarpet`. It also recognizes the gems that compile `.es6` and `.ejs` files.
- `version` no longer calls `cgi` unnecessary. Ruby 4.0 dropped most of it.
- `missing` reports code that uses `CGI.parse` or another dropped part of cgi when the lockfile lacks the gem. Use `--ruby 4.0` to check before an upgrade.
- `deprecated` recognizes many more README notices, such as "This project is no longer maintained" and "Discontinued", and quotes them. Before, it only knew "This gem is deprecated".
- `deprecated` no longer looks up gems from other sources on RubyGems.org. It could judge a private gem or a fork by a public gem of the same name.
- `deprecated` suggests an update instead of a replacement when a version was yanked.

## 0.5.1 (2026-12-24)

- `clean --auto-fix` no longer removes gems that work without being named in the code: those that add validators or helpers to Rails, register with or configure another library, or are picked up by ExecJS or MultiJSON. `unused` now reports them as `warning` instead of `danger`.
- `unused` finds commands in shell scripts at the top of the project, such as `docker_start.sh`.
- `unused` recognizes more ways to use a gem: `.scss`, `.sass`, `.coffee`, and `.eco` files, commands that Ruby code or Rake tasks run through `bundle exec`, and declarations such as `acts_as_paranoid` and `expose`.
- `clean` and `pr` also remove the comment above an entry when it described nothing else.
- `clean --dry-run` ends with `Would remove:` instead of `Removed:`.

## 0.5.0 (2026-12-24)

- Add `--format overrides`, which prints settings that ignore the current findings. An existing project can start with a clean report and only hear about new findings. Vulnerabilities are never ignored.
- The first scan of a project finishes much sooner, because the analyzers wait for the network at the same time.
- Scans of large projects use several processor cores.
- A terminal shows severities in color and a message while a scan is running. Set `NO_COLOR` for plain text.
- The last line of the terminal report is now in English, `Total: 5 (DANGER: 2, …)` instead of `検出: 5件 (DANGER: 2, …)`.
- Fix gemxray reporting itself as unused when it is in the Gemfile.
- Fix text that the Gemfile prints ending up in JSON and YAML output.

## 0.4.0 (2026-12-23)

- Add `security` analyzer that reports locked gem versions with known ruby-advisory-db vulnerabilities. It names the lowest version that fixes all of them and the Gemfile entry that installs a vulnerable indirect dependency. `security.ignore` leaves out single advisories.
- Add `deprecated` analyzer that reports yanked versions and gems whose post-install message or README announces a deprecation.
- Add `unmaintained` analyzer that reports gems without recent commits or releases on GitHub.
- Add `missing` analyzer that reports code requiring a gem that Ruby only bundles, such as `csv` since Ruby 3.4, while the bundle does not contain it.
- Add `--ruby VERSION` option and `ruby_version` setting to check a project against another Ruby version before an upgrade. The version is also read from `.ruby-version` and `.tool-versions`.
- Add `--except` option and `except` setting to leave out analyzers, and `overrides.<gem>.ignore` to silence single analyzers for a gem.
- Add `--format github` to show findings as GitHub Actions annotations.
- Add `cache_ttl` setting and `--no-cache` option. Responses from RubyGems and GitHub are now kept for a day.
- Support `gems.rb`, `gems.locked`, and files loaded with `eval_gemfile`.
- `clean` and `pr` only remove gems reported by the `unused`, `redundant`, or `version` analyzer. License and archive findings no longer make a gem a candidate, and `clean --auto-fix` requires the reason for the removal itself to be `danger`.
- `clean` shows the findings before it asks, and removes blocks that become empty.
- `pr` uses the default branch of `origin` unless `github.base_branch` is set, and returns to the branch you were on, also after a failure.
- `unused` scans the whole project instead of a fixed list of directories. `scan_dirs` is only needed for directories that are left out, such as `vendor/engines`.
- `unused` reports a gem as `warning` instead of `danger` when it may be used in ways that a scan cannot see, for example because it extends other code or because another gem requires it, and explains why.
- `redundant` points out gems that need an explicit `require` once their Gemfile entry is gone.
- `version` knows more gems whose features are built into Rails.
- `license` leaves out gems from a local `path`, and `licenses` shows the license of the locked version instead of the latest one.
- The terminal output shows where each gem is declared and what to do about it. JSON and YAML contain `gemfile_path` and `warnings`.
- Failed lookups are reported as warnings instead of presenting incomplete results as clean.
- Unknown commands and analyzers, malformed config files, and a missing Gemfile are reported as errors, and unknown settings as warnings.
- Scans are several times faster, especially the first one of a large project.
- Fix `unused` reporting many gems that are in use, such as those used through namespaced constants, executables, config files, database adapters, or declarations like `has_closure_tree`.
- Fix `version` recommending the removal of bundled gems, which Bundler only loads when the Gemfile lists them.
- Fix `redundant` relying on parents that are installed only in other groups, and ignoring entries with several version constraints.
- Fix `clean` and `pr` removing a redundant gem together with the gem that brings it in.
- Fix `clean` and `pr` removing the wrong entry when a gem is declared more than once, and not removing entries written as `gem("name")`.
- Fix `bundle install` running for the default Gemfile when `--gemfile` names another one.
- Fix `pr` failing when `gh` is not installed or the repository does not have the configured labels, and listing gems that were not removed.
- Fix lookups of gems from private sources on RubyGems.org, where the same name may belong to another gem.
- Fix GitHub lookups for renamed repositories and repository names that contain dots.

## 0.3.0 (2026-04-17)

- Add `license` analyzer that checks gem licenses against a configurable allowed list. Unknown licenses are reported as `warning` by default, or `danger` when `license.deny_unknown` is enabled. License matching uses fingerprint normalization for flexible comparison (e.g. "The MIT License" matches "MIT").
- Add `archive` analyzer that detects gems whose GitHub source repository has been archived. Uses the GitHub API with configurable token via `archive.github_token_env`.
- Add `licenses` command to list all gem licenses in table, JSON, or YAML format.
- Both new analyzers run by default and can be disabled via `enabled: false` in config or excluded with `--only`.

## 0.2.0 (2026-04-06)

- Add `--fail-on` option and `ci_fail_on` config field to control the minimum severity that causes `scan --ci` to exit with status 1. Previously, any finding triggered a failure; now only findings at or above the specified level do. The default is `warning`.

## 0.1.0 (2026-03-27)

- Initial release.