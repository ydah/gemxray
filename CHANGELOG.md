# Changelog

## Unreleased

### Before you upgrade

- `scan --ci` may fail because of new `danger` findings: vulnerabilities in the version of Bundler below `BUNDLED WITH` in the lockfile, yanked versions of gems that you only have as dependencies of others, and vulnerabilities in a version of Ruby that gemxray did not find before. For Bundler, run `bundle update --bundler`.
- `scan --ci` may fail because of new `warning` findings, too, unless you set `--fail-on danger`. Most of them come from `unused`, which finds more gems that Rails loads, but that your project does not use, such as `jbuilder` and `jquery-rails`. To accept a finding, add the gem to `whitelist` or put `# gemxray:ignore` behind its entry.
- `scan --ci --since` may fail for pull requests that passed before, because it now also reports what another version of a gem, Bundler, or Ruby brings in, and gems that the lockfile no longer has, although the code still uses them.
- `scan --ci --strict` fails if the Gemfile has gems that the lockfile lacks, until you run `bundle install`.
- A relative path in `security.advisory_db_path` starts from the directory of the project, like `scan_dirs`, and no longer from the directory where you run gemxray. If these are not the same for you, change the path.

### Added

- `licenses --format cyclonedx` writes a software bill of materials (SBOM) in the format CycloneDX 1.6, with the versions, licenses, checksums, and dependencies of all gems in the lockfile.
- `security` reports known vulnerabilities in the version of Bundler that the lockfile names below `BUNDLED WITH`, because Bundler switches to that version.
- `security` finds the version of Ruby in more places: in a `Dockerfile` that takes it from any `ARG` or a default, as in `FROM ruby:${VERSION}` or `FROM ruby:${RUBY_VERSION:-3.4.9}`, in a `Containerfile`, in `docker/`, `.docker/`, and `.dockerdev/`, and in a `mise.toml` with `ruby = { version = "3.4.9" }` or a list. Before, it left out Ruby there without a word.
- `security` warns about gems that are in the Gemfile, but not in the lockfile, because it cannot check them for vulnerabilities. Before, it left them out without a word.
- `security` tells if the fixed version no longer installs a gem that you may need. For example, `image_processing` 2 no longer installs `ruby-vips`, which Rails needs for image variants with libvips.
- `unused` finds gems that only render files of one type if the project has no such file, for example `jbuilder`, which `rails new` adds to every application, and also `haml-rails`, `slim-rails`, `rabl`, `coffee-rails`, and `caxlsx_rails`. Before, it took them for used, because Rails loads them.
- `unused` finds 36 popular gems that Rails loads, but that do nothing until your code calls them, such as `simple_form`, `kaminari`, `carrierwave`, `pundit`, and `view_component`. Before, it took them for used, because Rails loads them.
- `unused` finds ten popular gems with JavaScript or CSS and a few helpers, such as `jquery-rails`, `cocoon`, `chartkick`, and `font-awesome-rails`, and also `bootstrap`, if the project uses neither.
- `unused` tells if a dependency of another gem installs the unused gem, too, so that you know that nothing gets lost with the entry.
- `unused` also names the command that someone may run by hand for gems that extend other code, such as `rerun` or `mutant`.
- `version --ruby` and `version --rails` name the command for each gem that you can update before the upgrade, and the end of the report combines these commands.
- `missing --ruby` finds gems in the lockfile that no longer load with the new Ruby, because they need a library that it only bundles as a gem, and do not declare it. For example, `jwt` 2.7.0 needs `base64`, and Rails 7.0.8 needs `base64`, `benchmark`, `bigdecimal`, `drb`, and `mutex_m`. The finding names the gem to add, and the version that installs it by itself.
- `missing` names the command that adds the gem, such as `bundle add csv`. If several gems are missing, the end of the report has one command for all of them.
- `missing` also asks for a `require` where adding the gem is not enough: in the code of a gem, and in applications that do not call `Bundler.require`.
- `missing` reports a gem that your application requires or whose constant it uses, but that is only there because another gem installs it, such as `faraday` through `octokit`. The finding is an `info`, so `scan --ci` does not fail because of it by default. It is a `warning` if production needs the gem, but only gems for development and test install it. Projects with a gemspec are left out.
- `deprecated` also finds yanked versions of gems that you only have as dependencies of others, because `bundle install` fails without them, too.
- `deprecated` names the replacement for `hamlit` (`haml` 6), `erubis` (`erubi`), `devise_security_extension` (`devise-security`), and `ruby-kafka` (`rdkafka`).
- `deprecated` quotes the paragraph below a heading in a README that only says "Deprecation Notice" or the like, because it often names the replacement.
- `scan --since` also reports a gem, Bundler, or Ruby if your changes move it to a version with a vulnerability, a yanked version, ended support, or a license problem that the earlier version did not have, or if they add a file with such a Ruby, such as `.ruby-version` or a `Dockerfile`. If they add a whole project with its Gemfile, it reports all findings. Before, it only counted them as findings that are not shown.
- `missing` finds gems that only development and test have, although a view uses one of their helpers, such as `simple_form_for`.
- `scan --since` reports gems that are no longer in the lockfile, although the code or a view still uses them.
- `security.advisory_db_path` can start with `~`.
- `why` shows what the code still seems to use of a gem that is no longer in the bundle. Before, it only said that the gem is not there.
- The formats `github`, `gitlab`, and `sarif` show `missing` gems on the line of the code that needs them, instead of the first line of the Gemfile. In JSON and YAML, the reason has the `path` and the `line`.
- gemxray follows more overrides of Bundler 4.1. With `override "tables", required_ruby_version: :ignore_upper`, `version --ruby` no longer says that the gem rules out the new Ruby. With `override "rack", with: "other", in: "sinatra"`, reports show that `sinatra` installs `other`, and `security` no longer suggests an update that the override prevents.

### Fewer wrong findings

- `unused` no longer reports a gem whose command only runs in a `Containerfile`, a `Dockerfile` in `docker/`, `.docker/`, or `.dockerdev/`, or as `bundle exec …` in more places: files such as `fly.toml`, `render.yaml`, and `app.json`, all files of CI services in directories such as `.buildkite/`, hooks in `.husky/`, `.githooks/`, and `.kamal/hooks/`, `.devcontainer/`, and shell scripts in `scripts/`, `docker/`, and `deploy/`.
- `unused` no longer reports a gem such as `base64` or `bigdecimal` that Ruby used to have, if another gem in the lockfile does not load without it and does not declare it. `why` names that gem.
- `unused` finds what gems with more than 500 files, such as `rubocop`, require without declaring it. Before, it only looked at the first 500 files.
- `unused` no longer reports a dependency in a gemspec that the code only uses through a method that gemxray knows, such as `bcrypt` for `has_secure_password` or `globalize` for `translates`.
- `unused` no longer reports `sass-rails` in Rails applications without Sass files, because it also compresses the CSS in production. The same goes for other gems that load a dependency such as `sassc-rails` with `require "sassc/rails"`.
- `unused` recognizes `mini_racer` in `ExecJS.runtime = ExecJS::Runtimes::MiniRacer`, `omniauth` in `request.env["omniauth.auth"]`, `colorize` in `"text".red`, and `eventmachine` in `EM.run`.
- `unused` recognizes `devise-argon2`, `devise-encryptable`, `devise_ldap_authenticatable`, `devise_zxcvbn`, and four other extensions by their modules, as in `devise :database_authenticatable, :argon2`.
- `unused` no longer reports gems that extend the command `gem`, such as `gem-release`, as `danger`, so `clean --auto-fix` keeps them.
- `unused` no longer reports the clients that `httpi` (part of `savon` 2) picks by itself, such as `excon`, or the databases of `geocoder`, such as `maxminddb`, as `danger`.
- `unused` no longer reports `kramdown-parser-gfm`, or gems that show the notifications of `guard`, such as `terminal-notifier-guard`, as `danger`.
- `redundant` reports an entry that loads a certain file, such as `gem "activesupport", require: "active_support/all"`, as `info` and says so, because code can depend on that file without a trace.
- `unused` recognizes `mdl`, `rufo`, `syntax_tree`, and `github_changelog_generator` by their configuration files, `rexical` by files such as `lib/lexer.rex`, and `redcarpet` by `--markup markdown` in `.yardopts`.
- `unused` recognizes gems for tests in `config.hook_into :webmock`, `config.mock_with :rr`, `driven_by :cuprite`, and `--format RSpec::Github::Formatter`, and by the methods `stub_request` and `be_axe_clean`.
- `unused` recognizes the drivers behind `Sequel.sqlite("app.db")`, `Sequel.postgres`, and similar methods.
- `unused` no longer reports `rake-compiler` in gems with an extension in Rust, whose `Rakefile` uses `RbSys::ExtensionTask`.
- `missing` no longer takes an attribute such as `retry_count` for a method of a gem that only development and test have, such as `rspec-retry`.
- `missing` no longer suggests to add a gem such as `csv` that you have just added to the Gemfile, but not yet installed.
- `license` no longer says that a gem has no license information if it could not read the gem, for example without a network or for a private gem that is not installed. It says so, and suggests to run `bundle install`.

### Fixed

- `clean` also removes a gem that is alone in a block on a single line, as in `group(:test) { gem "webmock" }`, and conditions that have no entries left.
- `version --rails` names the exact version of Rails that needs a limit for another gem, such as `Rails 7.2.4 needs minitest >= 5.1, < 6`, and says whether to add or to change that limit in the Gemfile. Without the limit, Bundler could take an older version such as 7.2.3 without a word.
- The combined command at the end of a report updates Rails first, as in `bundle update --conservative rails && bundle update --conservative puma sidekiq`. In a single command, Bundler could leave Rails at its old version without a word.
- `security` suggests a higher fixed version if the lowest one needs other changes and the higher one does not. For example, it suggests `sidekiq` 7.1.3 instead of 6.5.10, which needs an older `redis`.
- `scan` no longer stops with a stack trace if the Gemfile has an invalid version, as in `gem "rack", "oops"`, and that gem has a known vulnerability. It reports the vulnerability, and still warns that the Gemfile could not be evaluated.
- gemxray no longer stops with a stack trace at some mistakes in `.gemxray.yml`, such as a number as the name of a setting or a list for `gemfile_path`, and says what is wrong. Branches that look like numbers need quotes, as in `base_branch: "1.10"`, because YAML reads them as `1.1` otherwise.
- A scan with `--gemfile app/Gemfile` no longer stops with an error if `security.advisory_db_path` is a relative path.
- Reports no longer count the line `installed through …` as one more vulnerability, hide it behind long lists of them, or repeat it for a gem with several findings.
- If a gem has several findings, the advice for the most severe one comes first.

## 0.7.0 (2026-12-27)

### Before you upgrade

- `scan --ci` may fail because of vulnerabilities in your version of Ruby, which `security` now reports. Update Ruby, or accept them with `overrides.ruby.ignore: [security]`.
- `--format yaml` has plain names such as `results:` instead of the Ruby symbols `:results:`, for `licenses` as well. Tools such as `yq` and `YAML.safe_load` can read the report now, and its data is the same as with `--format json`. If a Ruby script of yours reads the report, replace `report[:results]` with `report["results"]`.
- `scan --ci` may fail because of new findings, most of all if your project is a gem. `missing` and `redundant` now compare its gemspec with the code and the Gemfile, and report a `warning`.
- In projects without Rails, `unused` now reports gems with a Railtie, such as `typhoeus`, if nothing uses them. They are a `danger`, so `clean --auto-fix` removes them, unless another gem may need them. Gems that extend other code, such as `scout_apm`, are not reported.
- `scan --ci` may fail because of new `warning` findings of `missing`, such as `OpenStruct.new` with Ruby 4.0. If `.gemxray.yml` sets `ruby_version`, `version` also reports locked gems that do not allow that version.
- When `security` finds a vulnerability, it now reads `index.rubygems.org` for its suggestion. If your network blocks that host, gemxray prints a warning, which `--strict` turns into a failure.
- If you created `.gemxray.yml` with `gemxray init`, look for entries about `puma`, `bootsnap`, and `tzinfo-data` that you did not add yourself, and remove them. They hide all findings about these gems, even vulnerabilities. `init` now writes its examples as comments.
- `scan --ci` may fail because of new `warning` findings about gems that only have JavaScript, CSS, or image files, about gems that production does not load, and about gems that another gem or a newer Rails replaced. Correct the Gemfile, or [silence the finding](https://ydah.github.io/gemxray/reference/configuration/#silence-a-finding).
- gemxray stops at settings of the wrong kind, such as `threshold_days: two`, `security: false`, or `enabled: "no"`, and says what it expects. Write `true` or `false` without quotes.
- More unused libraries are a `danger` instead of a `warning`. `scan --ci --fail-on danger` may fail because of them, and `clean --auto-fix` removes them. Preview the changes with `gemxray clean --auto-fix --dry-run`.
- Some findings are `info` instead of `warning` now and no longer fail `scan --ci` by default. These are redundant gems that your project uses directly, and entries that only limit the version of another gem's dependency or point it to a fork, such as `gem "rexml", ">= 3.4.2"`.

### Added

- `security` also checks Ruby itself, if the Gemfile, `.ruby-version`, `.tool-versions`, `mise.toml`, or a `Dockerfile` names its exact version. It suggests the lowest version without known vulnerabilities.
- gemxray also finds the version of Ruby in `mise.toml`, and in a `Dockerfile` if no other file names one.
- `--format markdown` prints the findings as a table, for example for a comment on a pull request. The [guide](https://ydah.github.io/gemxray/reference/ci/#comment-on-the-pull-request) has a step for GitHub Actions.
- `gemxray why redis` shows where your code uses a gem, and which gems need it. It tells why `unused` does not report the gem, and helps before you remove one. It has `--format json` and `--format yaml` for scripts.
- If your project is a gem, `missing` also reports libraries such as `csv` that the code in `lib` or a command of the gem needs and the Gemfile lists, but the gemspec does not declare. Those who install your gem do not get them.
- `missing` also reports other gems that `lib` requires but the gemspec does not declare, such as `faraday`. Only files that your gem always loads count, so an optional `lib/tidy/rspec.rb` is no problem. The same goes for files that a command such as `exe/tidy` always loads. If your gem uses Zeitwerk, these are all files that its loader does not leave out. Both checks skip code that is not among the `files` of the gemspec.
- The suggestions of `missing` name the gemspec that lacks the dependency, also that of a gem in the project that the Gemfile uses with `path:`.
- If your project is a gem, `redundant` reports entries in the Gemfile that the gemspec already declares, or that one of its dependencies installs.
- These checks of the gemspec, and `scan --since`, also cover projects with several gems, whose Gemfile has lines such as `gemspec path: "core"`.
- Reports in the terminal and on the summary page of GitHub Actions end with the gems whose versions you have to change in the Gemfile to fix the other vulnerabilities. For example, a single entry for `rails` can hold back the fixes for six gems.
- `--gemfile gemfiles/rails_8.gemfile` reads the code of the project above `gemfiles`.
- `gemfile_locations` in JSON and YAML lists all entries of a gem that the Gemfile declares more than once.
- Reports show the line of entries that share it with other code, such as `if ENV["CI"] then gem "simplecov" end` or `%w[rack puma].each { |name| gem name }`, and `# gemxray:ignore` works there. `clean` leaves such entries alone, and now says so.
- Files that the Gemfile loads with `eval_gemfile` from outside of the project can have `# gemxray:ignore` comments, too, and reports show the lines of their gems. `clean` still leaves these files alone, and lists their gems as skipped.
- `deprecated` names the replacement for `sassc-rails` (`dartsass-sprockets`) and `coveralls` (`coveralls_reborn`).
- `--rails VERSION` and the setting `rails_version` check against another Rails version. Run `gemxray scan --only version --rails 8.0` before an upgrade to see which gems it makes unnecessary.
- With `--rails` or `--ruby`, `version` also reports the locked gems that do not allow that version, and names the lowest version that does, or the Ruby version that it needs first. It also tells if that version of Rails needs a newer Ruby or a gem that the Gemfile rules out, whether you can update the gem before the upgrade, and if the Gemfile or another gem requires an older version of it or of a gem that it needs. These findings have the new type `upgrade_blocked`. For a version of Rails that does not exist, gemxray prints a warning.
- `missing` also reports code that uses a library which Ruby no longer includes without requiring it, such as `OpenStruct.new` with Ruby 4.0 or `CSV.parse` with Ruby 3.4. Run `gemxray scan --only missing --ruby 4.0` to see such code before you upgrade.
- `missing` also reads `autoload :CSV, "csv"`.
- `gemxray help scan` lists the options of a command, as `gemxray scan --help` does.
- gemxray knows Ruby 4.1. `missing` reports code that requires `prism`, `tsort`, or `win32-registry`, which now have to be in the Gemfile, and `net-ftp` or `net-pop`, which Ruby no longer ships.
- `security` suggests a fixed version that the Gemfile and the other gems allow if there is one, even if a lower one is fixed, too. It also considers `override "rack", version: ">= 3.1"` from Bundler 4.1, and tells if the fixed version needs a version of another gem that `bundle update` cannot reach. For a gem of Rails, it suggests `bundle update --conservative rails` if the Gemfile allows a better version, and names what limits `rails` otherwise.
- `security`, `redundant`, and `missing` warn if the lockfile has no gems although the Gemfile has some, because they cannot check much then.
- `version` knows 14 more gems whose features are part of Rails by now, such as `activerecord-trilogy-adapter`, `activerecord-explain-analyze`, `activerecord-enhancedsqlite3-adapter`, `redis-rails`, and `test_after_commit`.
- `missing` finds code that works in development and in tests but fails in production, because the Gemfile has the gem only for these groups. For example, a model uses `HTTParty` or `has_ancestry`, but `httparty` or `ancestry` is in `group :test`. These findings are a `warning`. They need a lockfile, and projects with a gemspec are left out.
- `scan --since origin/main` reports only findings that your changes since then can cause: about gems that you added, removed, or declared differently, gems that your code no longer uses, gems that production now lacks, and gems that a new version of Ruby or Rails replaces. In CI, a pull request no longer fails because of older findings.
- `deprecated` reports gems that continue under another name and names the new one, such as `factory_bot` for `factory_girl`, `sentry-ruby` for `sentry-raven`, or `datadog` for `ddtrace`.
- A comment in the Gemfile silences a finding right where the gem is: `gem "puma" # gemxray:ignore unused -- systemd starts it`.
- `unused` finds gems that only have JavaScript, CSS, or image files, such as `select2-rails` or `momentjs-rails`, when your project does not load any of them. These findings are a `warning`, so `clean --auto-fix` does not remove the gems. The first scan after the upgrade downloads gems that are not installed once more, because gemxray now needs their lists of files.
- Reports in the terminal and on the summary page of GitHub Actions end with a single `bundle update` command for all vulnerable gems that can be updated right away.
- `clean` accepts two more answers when it asks about a gem: `a` removes it and all that follow, and `q` keeps them. It also shows the line in the Gemfile and how many questions are left.
- `security` warns about gem sources and Git repositories with an `http://` or `git://` address, because gems can be replaced on the way.
- When a gem cannot be updated to a version without known vulnerabilities yet, `security` tells how many of them an update within the current limits fixes.
- With the new setting `security.danger_cvss: 7.0`, vulnerabilities with a lower CVSS score are only a `warning`. `scan --ci --fail-on danger` then fails for serious ones only.
- `security` shows the CVSS score of each vulnerability, such as `CVSS 9.8 critical`, and lists the most severe ones first. JSON and YAML reports have the score as `cvss`.
- `--format gitlab` prints a Code Quality report, which GitLab shows in merge requests.
- `security` reports a Ruby or Rails whose release series no longer receives security fixes, and tells you 90 days ahead, as the new type `end_of_life`. To keep such a series, add it to `security.ignore`, such as `rails-7.0-eol`.
- In an application, `unused` reports gems that only the tests use and tools such as `rubocop` if production installs them as well, as the new type `development_only`.
- If your project is a gem, `unused` reports dependencies in its gemspec that the code does not use, or that only the tests use, as the new type `unused_dependency`. Everyone who installs your gem gets them.
- `--format junit` prints the findings as test results, which CircleCI, Jenkins, and others show.
- `--format sarif` prints a report that GitHub code scanning and other tools can import.
- `licenses --format csv` prints the list for a spreadsheet.
- `licenses --all` includes the gems that others depend on. With the new setting `license.dependencies: true`, `scan` checks their licenses too and names the gem that brings them in.
- `license` and `licenses` read the license file of a gem whose gemspec declares no license, and recognize the texts of MIT, Apache-2.0, BSD, ISC, MPL-2.0, and WTFPL. The license stays unknown if the file differs from the standard text, for example because it also limits the use. Before, gems such as `standard` counted as unknown.
- Projects with `source "https://gem.coop"` get the same results as with RubyGems.org, which it mirrors.
- `clean` names the backup file, and says to run `bundle install` if it did not do so itself.
- `scan --ci --strict` also fails when a warning says that the scan is incomplete, for example because the advisories could not be downloaded.
- If a vulnerability has no fix, `security` names the entry of the Gemfile that installs the gem, and the setting that accepts the risk. Before, it said to replace gems that are not in your Gemfile.

### Faster

- With RubyGems 3.5 or later, `license`, `licenses`, and `deprecated` look up gems that are not installed several times as fast. For these gems, `licenses` now shows the homepage of the version you use, not that of the latest one.
- The first scan takes much less time, which matters most in CI. gemxray downloads several gems at the same time, reads the code of your gems in several processes, and no longer downloads installed gems without Ruby code, such as `rails`, `sorbet-static`, and `grpc-tools`.
- Scans after the first one take between a third and two thirds less time. gemxray remembers what it found in the code of your gems, and reads a gem again only when it is installed again. So it does not notice if you edit the code of an installed gem. Without a lockfile, it also remembers the latest versions for as long as `cache_ttl` says.

### Smaller cache

- gemxray removes data from `~/.gemxray/cache` that it has not used for 30 days. Before, the code of every version it ever inspected stayed there.

### Fewer wrong findings

- Many unused libraries, such as `faraday`, `jwt`, and `rqrcode`, are now a `danger` instead of a `warning`, so `clean --auto-fix` can remove them. gemxray took checks such as `NAMES.include?(name)`, changes to the classes of the gem itself, and examples in comments for signs that a gem extends other code.
- `unused` accepts gems that only load another gem into Rails, such as `dotenv-rails` and `rails_12factor`.
- `unused` reads the code of gems that ship with Ruby, and of the few gems with an unusual load path, such as `php-serialize`. Before, it could not tell whether these are used.
- A gem that another gem installs as well is only a `warning` if the project has an `Appraisals` file, because older versions of the other gem may not install it.
- `unused` recognizes gems by a call that carries their name, such as `attr_encrypted :token` for `attr_encrypted`.
- `unused` recognizes `azure-blob` in `config/storage.yml`, `charlock_holmes` by `detect_encoding`, `csv_shaper` by its templates, and `newrelic_rpm` by its configuration.
- `unused` explains that `net-ssh` uses `ed25519`, `bcrypt_pbkdf`, and `x25519` when they are installed. `clean --auto-fix` no longer removes them.
- `unused` recognizes the plugins of static sites: gems in `_config.yml` and in the `jekyll_plugins` and `nanoc` groups, and Middleman extensions and engines such as `activate :blog` and `set :markdown_engine, :redcarpet`.

`unused` and `redundant` now find these uses of a gem:

- in `Rakefile`, `Dangerfile`, and similar files in every directory instead of only the top one
- in Ruby scripts without an extension, such as `script/monitor` with `#!/usr/bin/env ruby`
- by a plugin name: `plugin :statsd` for Puma, `plugin :rodauth` for Roda, `--plugin junk` for YARD, `provider :github` for OmniAuth, and `session_store :redis_session_store`
- by a symbol in a setting, such as `config.active_job.queue_adapter = :sneakers` in `config/environments/production.rb`
- by the name of a Faraday extension: `request :retry` for `faraday-retry`, `adapter :typhoeus` for `faraday-typhoeus`
- by a database adapter, such as `establish_connection(adapter: "sqlite3")`, `Sequel.connect("sqlite://app.db")`, `DATABASE_URL=postgres://localhost/app` in `.env` or `compose.yml`, or `config/docker/database.yml`, also for gems such as `activerecord-postgis-adapter` and JDBC gems such as `activerecord-jdbcsqlite3-adapter`
- by Ruby code that runs a command of the gem, such as `system("asciidoctor", path)`
- by a command in `package.json`, `Makefile`, `Justfile`, and similar files, such as `bundle exec erblint`, and `i18n-js` also by its npm package
- by a call in a template, such as `<%= active_link_to "Home", root_path %>` or `%li= gravatar_image_tag email`
- by a method: `has_one_time_password` for `active_model_otp`, `import` for `activerecord-import`, `amoeba` for `amoeba`, `two_factor_authenticatable` for `devise-two-factor`, `semantic_form_for` for `formtastic`, `gon` for `gon`, `median` for `active_median`, `nested_form_for` for `nested_form`, `MultiJson.use :oj` for `oj`, `page_entries_info` and `paginates_per` for `kaminari`, `positioned` for `positioning`, `svg IO.read(path)` for `prawn-svg`, `ransack` and `sort_link` for `ransack`, `content_tag_for` and `div_for` for `record_tag_helper`, `localized` for `route_translator`, `save_and_open_page` for `launchy`, `respond_with` for `responders`, `safely` for `safely_block`, `state_machine` for `state_machines-activerecord`, `stubs` for `mocha`, `to_ascii` for `unidecoder`, and `translates` for `globalize` and `json_translate`
- by an RSpec matcher, such as `expect(page).to have_tag("p")` for `rspec-html-matchers`, and by other helpers in specs: `its(:name)` for `rspec-its`, `have(3).items` for `rspec-collection_matchers`, `with_them` for `rspec-parameterized`, and `mock_model` for `rspec-activemodel-mocks`
- by the files of a tool: `config.ru` for `puma` and `rackup`, `Appraisals` for `appraisal`, `_config.yml` for `jekyll`, `Podfile` for `cocoapods`, `Fastfile` for `fastlane` and its plugins, `kitchen.yml` for `test-kitchen` and plugins such as `kitchen-dokken`, `Rakefile` for `rake`, `.yardopts` for `yard`, `*.feature` for `cucumber`, and similar files for `asciidoctor`, `berkshelf`, `middleman`, and `puppet`
- by the file of a scheduler: `config/schedule.rb` for `whenever`, `config/schedule.yml` for `sidekiq-cron`, and `:schedule:` in `config/sidekiq.yml` for `sidekiq-scheduler`
- by a validator in a module, such as `'valid_email_2/email': true` for `valid_email2`
- by the type of a spec, such as `type: :feature` for `capybara`, or by an authentication method, `XOAUTH2` for `gmail_xoauth`

`unused` also says when Capybara uses `launchy`, Octokit uses `faraday-retry`, or i18n-tasks uses `deepl-rb` or `ruby-openai`.

They also inspect gems from public GitHub repositories that are not installed, at the revision in the lockfile.

`clean --auto-fix` no longer removes:

- database adapters when Active Record or Sequel is installed
- `ed25519` when `ssh_data` is installed, and Markdown libraries such as `bluecloth` when YARD is installed
- any gem when there is no Ruby code in the directory of the Gemfile
- gems for which another gem looks with `defined?`, such as `elasticsearch` when Searchkick is installed, and `hiredis-client` when `redis-client` is
- gems that install another gem which your code uses. For example, code that uses `Faraday` fails without `twilio-ruby` if no other gem installs `faraday`. `unused` names the other gem, so that you can add it to the Gemfile
- gems with a command that someone may run by hand, such as `iodine`
- gems that add themselves to a list of another library, such as `prawn-svg`
- gems with a method that can be called everywhere, such as `tp` from `table_print`
- any gem while another gem of the Gemfile can neither be found on this machine nor be downloaded, for example without a network, because that gem may need it
- gems that a dependency of another gem requires without declaring it
- gems that extend classes of Ruby, such as `andand`, in more cases
- any gem while a Git submodule of the project is not checked out, because the code in it may use the gem
- any gem while a part of the code cannot be read, for example because a directory in `scan_dirs` does not exist

Other analyzers:

- `version` no longer reports default gems that are only for other implementations of Ruby, such as `gem "psych", platforms: :jruby`, or a `zeitwerk` entry with a version requirement.
- `deprecated` no longer reports gems whose original author handed them over to others, such as `inherited_resources`. It shows a notice to the end of its paragraph, which often names the successor, and finds more kinds of notices, such as `### Status: UNMAINTAINED` or "no longer under active development".
- `security` looks for new vulnerabilities every hour. It could miss them for a day, because it kept the data that long.
- `pr` leaves out `info` findings, such as redundant gems that your project uses directly, and names them. Use `clean` to decide about each of them.
- A gem with several findings shows the most severe one first.
- The report in the terminal shows the five most severe vulnerabilities of a gem and the number of the others. The other formats list all of them.
- `license` and `archive` say what you can do about a finding. If a gem has several licenses, `license` also names those that you allow.
- `license` accepts more ways to write the name of an allowed license, such as `Apache 2` for `Apache-2.0` and `GPLv2` for `GPL-2.0`.
- `missing` no longer reports `benchmark` for `require "benchmark/ips"`, which belongs to `benchmark-ips`.

### Fixed

- Without a lockfile, gemxray sent the names of gems from a private server to RubyGems.org. Now it only looks up gems that come from there.
- In a Gemfile with a quote that is not closed, gemxray also reads the gems after it.
- `redundant` no longer reports a gem inside of a `source` block, because the entry decides where the gem comes from.
- If `.ruby-version` names another version of Ruby than the lockfile, gemxray uses that of `.ruby-version`. Bundler can leave an older one in the lockfile after an update, so `missing` did not report gems such as `csv` that no longer come with Ruby.
- In a repository with several projects, gemxray also finds a `.ruby-version` above the directory of the project.
- `missing` also checks projects whose Gemfile has no gems.
- If the Gemfile starts with a byte order mark, as some editors on Windows write it, gemxray also finds a gem on its first line, and `clean` can remove it.
- `pr --gemfile Gemfile.next` works if that file is a link to the Gemfile. Before, it failed because there was nothing to commit.
- gemxray also reads `.gemxray.yaml`. Before, it ignored the settings there without a word.
- gemxray stops if `.gemxray.yml` is a link to a file that does not exist. Before, it went on without settings, so `clean` could remove gems that they protect.
- Text from commands in the Gemfile, as in `system("git fetch")`, no longer ends up in the report, where it broke JSON and other formats.
- `--format github` and `--format sarif` name files relative to the repository on Windows runners, too.
- `clean --dry-run`, warnings, and errors no longer show the user name and password in a URL, such as `git: "https://user:password@example.com/shop.git"`.
- gemxray reads a `.gemxray.yml` in UTF-16. Windows PowerShell writes it that way after `gemxray scan --format overrides > .gemxray.yml`.
- A `.ruby-version` in UTF-16, as PowerShell writes it, no longer stops gemxray. It also reads the version after a comment or a byte order mark.
- `clean --auto-fix` no longer removes entries such as `gem "rack", ENV["RACK_VERSION"]` or `gem "rack", "#{version}"` when the variable is not set. `unused` and `redundant` treat them like those with a version, and `version` leaves them out.
- `clean` no longer says that it removed a gem while a second entry stays, one that shares its line with other code or is in a file outside of the project.
- `clean` and `pr` no longer edit a Gemfile that another one loads with `eval_gemfile` if it has a lockfile of its own, because that would no longer match.
- `--gemfile api/Gemfile` works if that project has gems with `path:` and the current directory has no Gemfile. Before, gemxray stopped with the error `Could not locate Gemfile`.
- `deprecated` no longer says that a version has been yanked if it was published after gemxray last downloaded the list of versions. This `danger` could appear for a day after an update.
- If the Gemfile has to change for a fix, `security` suggests a version that is safe for all gems that are released together. Before, it could suggest a version for `activerecord` that left `actionpack` vulnerable.
- `unused` and `redundant` no longer ask you to remove entries with `force_ruby_platform: true` that choose the build of another gem's dependency.
- When `unused` asks you to verify a finding, the suggestion in JSON, YAML, and the reports for CI no longer says to remove the gem right away. For a finding with the severity `info`, such as a gem that another one installs but your code uses directly, it says to keep the entry if it is intentional.
- With `--gemfile api/Gemfile`, the suggested commands work in the current directory: `bundle install --gemfile api/Gemfile` after `clean`, and `bundle update --gemfile api/Gemfile --conservative rack` for a vulnerable gem. Before, Bundler did not find the Gemfile, or used the one in the current directory.
- `clean` no longer fails if the Gemfile has a comment that is not UTF-8.
- When `gh` fails and `pr` uses the GitHub API instead, it finds the repository also if the address of `origin` ends with `/`, uses `ssh.github.com:443`, or has a name for one of several SSH keys, such as `git@github.com-work:owner/repo.git`.
- `missing` reports the gem `nkf` for code with `require "kconv"`, which fails since Ruby 3.4 without that gem.
- `version` reports `gem "set"` and `gem "pathname"` for Ruby 4.0 and later, too, where they are part of Ruby itself.
- After a wrong option, gemxray names the command that lists the right ones, such as `gemxray help scan`, instead of printing the list of commands.
- If the Gemfile declares a gem more than once, the report shows each reason only once.
- `unused` also finds gems when the project lies in a directory of installed gems, such as one that `bundle open` shows, when the names come from a list such as `%w/jwt json/` or `"jwt json".split`, and when the only use is in a line of a longer string that starts with `#`, as in `# Made by #{Prawn::VERSION}` in a template for generated files.
- With Bundler 4.1, `unused` no longer reports the plugins of Bundler in the Gemfile, as in `plugin "bundler-example"`, as a `danger`.
- Text from elsewhere, such as a README that `deprecated` quotes or the name of a license, can no longer control the terminal or start a new line in the output.
- `redundant` also considers `install_if`, `if`, and blocks such as `platforms :jruby do` or `group(:test) {` in a Gemfile that cannot be evaluated, and passes over the lines of strings and lists there.
- `deprecated` finds notices below a title with a word such as "config" or a version, as in `# foo-config`, and notices such as "has been replaced by a new gem".
- `clean` and `pr` can remove entries with a comment that ends with the word "do", as in `gem "rack" # not sure what to do`, and also remove empty blocks with a comment, as in `group :test do # tests`.
- `security` no longer suggests `bundle update` for gems from Git or a local directory, because that cannot bring them to a fixed version.
- gemxray stops asking GitHub when it answers that requests come too fast.
- Without a working network, scans finish within about half a minute. Before, they could take hours behind a firewall that does not answer, and Ctrl-C did not always stop them on Ruby 4.0. gemxray now gives up on a server after a few failures in a row.
- When a server answers with an error such as 502, gemxray asks once more. Before, a short disturbance caused a warning, which fails `scan --ci --strict`.
- gemxray inspects gems that are not installed when it cannot write to the home directory, as in many containers. It then uses a temporary directory. Before, it only warned that these gems could not be downloaded.
- `clean --auto-fix` no longer removes gems from a Gemfile that cannot be evaluated, for example because of a merge conflict. `unused` reports these gems as `warning`.
- Before `clean` writes the Gemfile or a file that it evaluates, it checks that all other gems stay as they are. It skips entries where that is not the case, as in `gem "a", (version = "1.0")` if the next lines use `version`.
- `clean` no longer edits `gem` lines between `=begin` and `=end`, and changes nothing if the Gemfile would no longer be valid Ruby.
- `clean` removes entries with a line break between `gem(` and the name. Before, it skipped them.
- `unused` reports `warning` instead of `danger` when a directory with code may not be opened, or is a link to a place outside of the project.
- `unused` follows links from the code to directories that it leaves out otherwise, as from `app/shared` to `vendor/shared`. Before, `clean --auto-fix` could remove gems that only this code uses.
- `unused` reads more kinds of files with Ruby code: `.cap`, `.ruby`, `.god`, `.eye`, `.pill`, `Appfile`, `Matchfile`, `Podfile`, `Schemafile`, and templates such as `.mjml` and `.herb`.
- `unused` reads directories with the name of a file, such as `app/parser.rb/`. Before, `clean --auto-fix` could remove gems that only the code in there uses.
- `unused` reads directories such as `app/controllers/vendor`. Only `vendor` and `tmp` outside of `app` and `lib` are left out.
- `unused` finds more uses of gems: libraries that are required from a list, as in `%w[jwt ox].each { |name| require name }`, or loaded with `autoload`, `load`, or `ruby -rjwt`, classes in the settings below `config`, as in `parser: RRule::Rule`, scripts in the directories of CI services such as `.github` and `.ci`, and Ruby code in the YAML files of `config` and of fixtures.
- `unused` recognizes `connection.adapter :excon` for versions of Faraday that load such libraries themselves.
- A warning says that `redundant` and `missing` cannot check anything when there is no lockfile. Before, they reported nothing without a word.
- `missing` skips files that check `RUBY_VERSION`, and the templates of generators.
- `license` understands SPDX expressions such as `MIT OR GPL-3.0`, and more names of the same license, such as `Mozilla Public License 2.0` for `MPL-2.0`. Before, it reported these licenses even if they were allowed.
- `deprecated` understands more notices in READMEs, such as "I no longer maintain this gem" and "DEPRECATED: use new_gem", and ignores sentences about old versions, such as "This gem is no longer supported on Ruby 1.9".
- `security` leaves out advisories that only concern JRuby, such as CVE-2026-126366 for msgpack, unless the lockfile is for JRuby.
- `redundant` no longer reports a gem when the other gem that installs it is limited to some platforms, or left out with `install_if`.
- gemxray treats `gem "rack", groups: [:default, :test]` like a gem without groups.
- `security` warns when it has to use older data because the current data cannot be downloaded.
- gemxray warns when `whitelist` or `overrides` seems to misspell a gem, as in `the settings name a gem that is not installed: sidekik (did you mean sidekiq?)`.
- Unexpected arguments cause an error, as in `gemxray scan api/Gemfile`. Before, gemxray ignored them and checked the Gemfile of the current directory. Use `--gemfile api/Gemfile`.
- Errors about a wrong value of an option or a severity list the values that you can use.
- When the Gemfile cannot be evaluated, the warning names the line and the reason, as in `Gemfile:3: syntax error, unexpected <<`. Before, it showed the first line of the Gemfile for syntax errors.
- A Gemfile or `.gemxray.yml` that may not be read causes an error message instead of a Ruby backtrace.
- Ctrl-C stops gemxray without printing a Ruby backtrace, even right after the start.
- A setting without a value, such as `enabled:` in the section `security`, keeps its default. Before, this turned off the analyzer.
- gemxray warns about unknown settings in `overrides.<gem>`, and suggests the right name for a misspelled setting: `unknown setting in .gemxray.yml: whitlist (did you mean whitelist?)`.
- Findings have a line number, and `clean` and `pr` can remove the gem, when its entry uses a variable from the Gemfile, such as `gem "rack", rack_version`. If a gem was declared more than once, they removed only the other entries before.
- `security` warns when it cannot read an advisory, for example because of a typo in your own copy of the database (`advisory_db_path`). Before, it skipped the advisory without a word.
- `pr` no longer tells you to delete the branch when the pull request was created but GitHub refused a label or a reviewer. It prints a warning instead. It also explains connection errors.
- On Windows, scans no longer stop with the error `Invalid argument` when a gem with a C extension, such as `bigdecimal`, is installed.
- On Windows, `clean` keeps the line endings of the Gemfile. Before, it changed those of the whole file if they were not CRLF. gemxray is now tested on Windows as well.
- When `whitelist` or `severity: ignore` hides a gem with known vulnerabilities, a warning says so. Add `ignore: [security]` for the gem to accept them.
- `unused` reports `uglifier`, `hiredis`, and `ruby-vips` when nothing uses them. Before, their own entries in the Gemfile counted as use.
- gemxray finds the Gemfile and `.gemxray.yml` when you run it in a subdirectory of a Git repository.
- `--gemfile api/Gemfile` uses the settings in `api/.gemxray.yml` when the current directory has none. Before, gemxray ignored them, so `clean` could remove a gem that they protect.
- `--gemfile` accepts a Gemfile in another directory that reads files next to it, such as `ruby File.read(".ruby-version")`.
- `license` and `licenses` find the license of a gem from GitHub when its gemspec has another name, is in a subdirectory, or declares none. `unused` inspects gems with such gemspecs, too.
- `deprecated` quotes README notices without the brackets of links.
- When `pr` pushed the branch but could not open the pull request, the error says how to go on.
- When `unused` could not inspect a gem, it says that the gem may not be installed.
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