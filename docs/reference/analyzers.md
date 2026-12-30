---
title: Analyzers
description: What each analyzer looks for, how sure it is, and what to do about a finding.
order: 4
---

All nine analyzers run by default. Choose some with `--only` or `--except`, or [turn them off](../configuration/#analyzer-settings) for a project.

| Analyzer | Reports | Severity | Removed by `clean` |
| --- | --- | --- | --- |
| [`unused`](#unused) | Nothing in the project refers to the gem | danger, warning, info | Yes |
| [`redundant`](#redundant) | Another gem in the Gemfile installs it | warning, info | Yes |
| [`version`](#version) | Ruby or Rails already includes it | warning | Yes |
| [`missing`](#missing) | Your code needs a gem that the lockfile lacks, that production does not load, or that only another gem installs | warning, info | No |
| [`security`](#security) | The locked version, or your version of Ruby or Bundler, has a known vulnerability, or Ruby or Rails no longer gets security fixes | danger, warning, info | No |
| [`license`](#license) | The license is unknown or not allowed | danger, warning | No |
| [`deprecated`](#deprecated) | The version was yanked or the gem is deprecated | danger, warning | No |
| [`archive`](#archive) | The GitHub repository is archived | warning | No |
| [`unmaintained`](#unmaintained) | The GitHub repository has no recent activity | warning | No |

## unused

Reports a gem when nothing in the project shows that you use it.

gemxray looks for these signs in Ruby files, in templates, and in scripts that start with `#!/usr/bin/env ruby`:

- a `require` of the gem or of a file in it
- a constant that the gem defines, such as `Faraday`
- a call to a method that is characteristic of the gem, such as a declaration in a model
- the kind of database in a URL such as `DATABASE_URL=postgres://localhost/app`, also in `.env*` files, for `pg`, `mysql2`, `sqlite3`, `tiny_tds`, and `trilogy`
- the gem's name or its commands in files such as `config/*.yml`, `bin/*`, `Procfile`, `Dockerfile`, `_config.yml`, `config.rb`, and CI workflows
- a dependency in a gemspec of the project, for an entry in the Gemfile
- Ruby code that runs one of its commands, such as `system("asciidoctor", path)`
- a command such as `bundle exec erblint` in `package.json`, a `Makefile`, the settings of a host or CI service such as `fly.toml`, Git hooks in `.husky/`, or shell scripts in directories such as `scripts/` and `docker/`
- a symbol in a setting, such as `queue_adapter = :sneakers`, or an RSpec matcher that the gem defines
- a Railtie, which makes Rails load the gem, if your project has Rails or the gem also extends other code
- a group that a tool loads itself: `jekyll_plugins` for Jekyll and `nanoc` for Nanoc

Some gems, such as `select2-rails`, only have JavaScript, CSS, or image files. Rails makes these available, but your application has to load them. gemxray therefore reports such a gem when no file of the project mentions its assets, for example with `//= require select2`, `@import "select2"`, or `image_tag "select2.png"`. A few popular gems, such as `jquery-rails`, `cocoon`, and `chartkick`, have helpers as well. gemxray reports them when the project uses neither.

Others only render files of one type, such as `jbuilder`, `haml-rails`, `slim-rails`, `rabl`, and `coffee-rails`. gemxray reports them when the project has no such file and its code does not mention them. These findings are at most a `warning`, because a view can also come from another gem.

Rails loads many other gems on its own, and gemxray cannot know what they do then, so it takes them for used. Popular gems that do nothing until your code calls them are the exception, for example `simple_form`, `kaminari`, `carrierwave`, `pundit`, and `view_component`. gemxray reports them with a `warning` when it finds no such call.

Well-known development tools, such as rspec, rubocop, and their plugins, are never reported as unused.

In an application, which has a directory `app` or a file `config.ru` but no gemspec, gemxray also looks for gems that only the files in `spec`, `test`, and `features` use, although production installs them:

```text
[INFO] webmock (development-only) Gemfile:4
  └─ only the tests use it, but production installs it as well
  → Consider moving this entry to the group test
```

The same goes for well-known development tools, such as rubocop and brakeman, unless a Rakefile or other code of the application loads them. gemxray leaves out tools that production often has a use for, such as rake, kamal, pry, and profilers.

These findings are always `info`, and `clean` and `pr` do not move the entry. gemxray does not know which groups you install, so it only looks at gems without a group and at those in `production`.

If your project is a gem, gemxray also checks the dependencies that its gemspec declares, because everyone who installs your gem gets them:

```text
[WARNING] tty-spinner (unused-dependency) widget.gemspec:9
  └─ widget.gemspec declares it, but no require or constant reference was found in the scanned code
  → Consider removing the dependency from widget.gemspec, so that those who install your gem do not get it
```

A dependency that only the tests use is reported as well, because it can be a development dependency. These findings are at most a `warning`, and `info` if there is a reason to doubt them. `clean` and `pr` never edit a gemspec. gemxray leaves out dependencies that another one installs anyway, because they often limit its version, and gems without a method of their own, because these only bundle others.

**Severity.** A finding is `danger` when gemxray found no sign of use and no reason to doubt that. It is `warning` when the gem is in a development or test group, or when the gem may work without leaving a trace. The report then says "verify manually because", followed by the reason. For example, the gem may be a plugin of another gem, another gem may need it without declaring it, your code may use a gem that only this one installs, a Git submodule may not be checked out, or a part of the code or another gem could not be read. It is `info` when the entry limits the version of another gem's dependency or points it to a fork, for example `gem "rexml", ">= 3.4.2"` to rule out a vulnerable version.

**What to do.** Remove the entry and run your tests. If you need the gem, [silence the finding](../configuration/#silence-a-finding).

## redundant

Reports a gem that another entry in the Gemfile already installs as a dependency, in the same groups.

```text
[WARNING] nokogiri (redundant) Gemfile:9
  └─ already installed as a dependency of rails (rails -> actionpack -> nokogiri)
```

If your project is a gem, an entry in the Gemfile for a dependency that the gemspec already declares is redundant, too. The same goes for gems in directories that the Gemfile loads with `gemspec path: "core"`.

**Severity.** `warning`, or `info` when you may have added the entry on purpose: it has a version requirement or one that the Gemfile chooses with code, such as `ENV["RACK_VERSION"]`, it loads a certain file, as in `require: "active_support/all"`, or your code uses the gem directly and nothing else in the project lists it. An entry that takes the gem from Git, a local directory, or another source is not redundant.

**What to do.** Keep the entry if your code uses the gem directly, so that the gem stays when the other one drops it. Otherwise, remove the entry if you don't care which version you get.

> Bundler only requires gems that the Gemfile lists. If your code relies on that, the report tells you to add a `require` when you remove the entry.

The `redundant_depth` setting limits how far gemxray follows dependencies. This analyzer needs a lockfile, and prints a warning without one.

## version

Reports an entry that your Ruby or Rails version makes unnecessary:

- The gem is a default gem of your Ruby version, or became part of Ruby itself like `set`, and the entry has no version requirement. Entries only for other implementations, such as `platforms: :jruby`, do not count.
- Your Rails version has the feature built in. For example, Rails 7.0 replaced most uses of marginalia with `ActiveRecord::QueryLogs`.

With `--ruby` or `--rails`, it also reports the gems in the lockfile that do not allow that version. It includes gems that you only have as dependencies of others:

```text
[WARNING] rails-i18n (upgrade-blocked) Gemfile:3
  └─ rails-i18n 7.0.10 requires railties >= 6.0.0, < 8, which rules out Rails 8.0
  → Update rails-i18n to 8.0.0, the lowest version that allows Rails 8.0; update it as part of the upgrade, because it rules out your current Ruby or Rails; what requires an older version has to change too: the Gemfile (~> 7.0)
```

It also reports `rails` if that version of Rails needs a newer Ruby than you have. Update the gems first that you can update before the upgrade. If the Gemfile or another gem requires an older version, the suggestion names what has to change too. gemxray looks at one gem at a time. Whether all updates fit together is up to Bundler. For gems from other sources than RubyGems.org, it only knows the limits on Rails in the lockfile.

**Severity.** `warning`.

**What to do.** Update the gems that block an upgrade first. For a default gem, remove the entry unless you want a newer release than the one in Ruby. For a Rails feature, move your code to the built-in one first.

gemxray takes the Ruby version from [several files](../troubleshooting/#the-wrong-ruby-version-is-used), and the Rails version from the lockfile or the Gemfile. Use `--ruby` or `--rails` to [check another version](../commands/#before-a-ruby-or-rails-upgrade).

## missing

Reports a `require` that will fail. Over time, Ruby turns parts of its standard library into bundled gems, such as csv in Ruby 3.4. Under Bundler, you can only require those if the lockfile contains them. Others are gone, such as net-ftp in Ruby 4.1. Files that rescue `LoadError` or check `RUBY_VERSION` are left out, and so are scripts that start with `#!`.

```text
[WARNING] csv (missing)
  └─ app/services/export.rb requires "csv", which Ruby 3.4.9 only bundles as a gem and Gemfile.lock does not contain
  → Consider adding gem "csv" to Gemfile (bundle add csv)
```

Some code uses such a library without a `require`, because another gem used to load it. gemxray reports the usual calls of base64, benchmark, bigdecimal, csv, logger, ostruct, and pstore, such as `CSV.parse` or `OpenStruct.new`, unless your project has a class of that name. Without `Bundler.require`, which Rails applications call, and in the code of a gem, the entry alone does not load the library. The finding then also asks for a `require`.

It also reports code that uses `CGI.parse` or another part of cgi that Ruby 4.0 dropped. Methods such as `CGI.escape` still work without the gem.

Many gems use such a library as well, but older versions of them do not declare it. They no longer load after you upgrade Ruby. If you name a version with `--ruby` or `ruby_version`, gemxray also looks at the gems in the lockfile:

```text
[WARNING] base64 (missing)
  └─ jwt 2.7.0 requires it, which Ruby 4.0 only bundles as a gem and Gemfile.lock does not contain
  → Add gem "base64" to the Gemfile (bundle add base64), or update jwt to 2.8.0, which installs it
```

This covers what a gem always loads, starting with `lib/<name of the gem>.rb`. It also covers extensions in C. gemxray does not report what a gem loads later, with `autoload` or in a method.

If your project is a gem, its gemspec has to declare such a library, because an entry in the Gemfile does not help those who install your gem. gemxray therefore also reports code in `app`, `lib`, or a command of the gem that needs a library that only the Gemfile lists. For all other gems, it reports a `require` in the files that your gem always loads, starting with `lib/<name of the gem>.rb` and the commands that the gemspec lists as `executables`. Only a `require` that always runs counts, so gemxray passes over files that only some users load, and a `require` in a method, under a condition, or before `rescue LoadError`. If the gem calls `Zeitwerk::Loader.for_gem` or `for_gem_extension`, all files that the loader manages count, because Rails loads them when it starts in production. Those that the gem leaves out with `ignore` or `do_not_eager_load` do not. If the gemspec lists its `files`, code that is not among them, such as a task for developers, does not count either. If the Gemfile loads gems from directories, as in `gemspec path: "core"`, gemxray looks at each of them.

Finally, it reports gems that your application uses, but that the Gemfile only has in the groups `development` and `test`. Such code passes all tests and fails after the deployment.

```text
[WARNING] httparty (missing) Gemfile:12
  └─ app/models/weather.rb uses HTTParty, but the Gemfile has the gem only for development and test, so production does not load it
  → Move gem "httparty" out of the groups development and test, or use it only where it is installed
```

gemxray looks for the constants of a gem and for calls such as `has_ancestry`, if the name of the method shows which gem it belongs to and no other gem in production has it.

For this, gemxray reads the Ruby files in `app` and `config/initializers`, as well as `config/application.rb`, `config/environments/production.rb`, and `config/puma.rb`. If there is no `app`, it reads `lib` instead. In ERB, Haml, and Slim files in `app`, it only looks for calls such as `simple_form_for`. It skips files that check the environment or whether the gem is there, such as with `Rails.env.development?` or `defined?(HTTParty)`, tests, and directories such as `previews`, `seeds`, and `tasks`. It also skips projects with a gemspec.

The last kind of finding is about code that works, but only by chance: it requires a gem that the Gemfile does not list, or uses a constant with its name, such as `Faraday`, and another gem happens to install it. An update of that other gem can take it away.

```text
[INFO] faraday (missing)
  └─ lib/client.rb requires "faraday", which the Gemfile does not list (installed through octokit -> faraday)
  → Consider adding gem "faraday" to Gemfile (bundle add faraday), so that your code still works if octokit no longer needs it
```

If only gems for development and test install it, but `app` or another part of production needs it, the finding is a `warning`, because the code fails after the deployment.

gemxray does not report parts of Rails or what Active Support installs, globalid, i18n, rack, and zeitwerk, gems that ship with Ruby and need no entry, or gems whose names start like that of a gem in the Gemfile, such as `rspec-core` next to `rspec`. It also skips projects with a gemspec, and directories that have a gemspec or a Gemfile of their own, such as engines.

If you compare with an earlier revision, as in `gemxray scan --since main`, gemxray also reports gems that the lockfile no longer has, but that the code still uses. For these, it looks at all code except tests, such as `lib`, Rake tasks, and `db/seeds.rb`.

```text
[WARNING] octokit (missing)
  └─ app/models/release.rb uses Octokit, but Gemfile.lock no longer contains the gem
  → Add gem "octokit" to Gemfile (bundle add octokit), or remove the code that needs it
```

The finding names one place. [`gemxray why octokit`](../commands/#why) shows the others.

**Severity.** `warning`, or `info` if another gem installs the gem.

**What to do.** Add the gem to your Gemfile, or move it out of the group. This analyzer needs a lockfile, and prints a warning without one.

## security

Compares every gem in the lockfile with the [Ruby Advisory Database](https://github.com/rubysec/ruby-advisory-db). It includes gems that you only have as dependencies of others. Without a lockfile, it can only check gems with an exact version in the Gemfile, and prints a warning. It also warns about gems that you added to the Gemfile without running `bundle install`. Advisories that only concern JRuby are left out, unless the lockfile lists the platform of JRuby.

```text
[DANGER] rubyzip (security-vulnerability) Gemfile:10
  └─ rubyzip 3.7.1 is affected by GHSA-fmhr-2h97-2qjq (…), CVSS 7.5 high; patched versions: >= 3.9.0
  → Update rubyzip to 3.9.0, the lowest listed version without known vulnerabilities: bundle update --conservative rubyzip
```

It also checks Ruby itself, and reports it under the name `ruby`:

```text
[DANGER] ruby (security-vulnerability) .ruby-version:1
  └─ ruby 3.4.12 is affected by CVE-2026-132825 (…), CVSS 7.4 high; patched versions: ~> 3.3.14 or ~> 3.4.13 or >= 4.0.10
  → Update Ruby in .ruby-version to 3.4.13, the lowest listed version without known vulnerabilities
```

This needs the exact version, from a line such as `ruby "3.4.12"` in the Gemfile, or from `.ruby-version`, `.tool-versions`, or `mise.toml`. A `Dockerfile` or `Containerfile` with `ARG RUBY_VERSION=3.4.12` or `FROM ruby:3.4.12` counts as well, also if the version comes from another `ARG`. gemxray looks for these files in the directory of the project, `docker/`, `.docker/`, and `.dockerdev/`, so you also notice an image that still has an old version. The version in the lockfile does not count, because Bundler can leave an older one there after you update Ruby. JRuby and TruffleRuby are not checked. If your Ruby comes from a Linux distribution that adds the fixes to an older version, use `overrides.ruby.ignore: [security]`, or write `# gemxray:ignore security` on the `ruby` line of the Gemfile.

The version of Bundler below `BUNDLED WITH` in the lockfile is checked, too, because Bundler installs that version and starts again with it. To update it, run `bundle update --bundler`. If you set the version in another way, such as with `BUNDLER_VERSION`, use `overrides.bundler.ignore: [security]`.

Vulnerabilities in a release series that nobody maintains any more stay open. The database does not tell this, so gemxray also reports a Ruby or Rails without security fixes:

```text
[WARNING] rails (end-of-life) Gemfile:3
  └─ Rails 7.0 has not received security fixes since 2025-04-01
  → Upgrade Rails to a series with longer support: 8.1; to see which gems have to change first, run gemxray scan --only version --rails 8.1
```

It tells you 90 days ahead as `info`. For Ruby, `3.1` without the last part of the version is enough here. The dates come with gemxray, so a new gemxray knows more of them. If you get fixes from someone else, add the series to `security.ignore`, such as `rails-7.0-eol` or `ruby-3.1-eol`.

It also prints a warning if the Gemfile or the lockfile has a source with an `http://` or `git://` address. Such connections are not encrypted, so gems can be replaced on the way.

**Severity.** `danger` for vulnerabilities. If the database has a CVSS score, the finding shows it with its rating: `critical` (9.0 or more), `high` (7.0), `medium` (4.0), or `low`. The vulnerabilities of a gem are listed by score, and those without a score come last. No score does not mean harmless, because new entries often have none yet. With [`security.danger_cvss`](../configuration/#security), less serious vulnerabilities become a `warning`.

**What to do.** Run the suggested command. If there are several, the end of the report combines them into one. If fixes need a change to the Gemfile, it also names the gems whose versions you have to change there. Often, a few of them hold back many others. When the Gemfile or another gem does not allow the fixed version, the report names those requirements instead, because they have to change too. Gems that are released together, such as those of Rails, count as one, so the command names `rails`. It also tells you if an update within the current limits already fixes some of the vulnerabilities, and if the fixed version no longer installs a gem that you may need, such as `ruby-vips` for `image_processing` 2. For a gem that is not in your Gemfile, the report shows which entry installs it. If a vulnerability does not affect you, list its identifier in [`security.ignore`](../configuration/#security).

## license

Reports a gem without license information. When you list the licenses you accept, it also reports every gem with another license.

```yaml
license:
  allowed:
    - MIT
    - Apache-2.0
    - Ruby
```

By default, only the gems in the Gemfile are checked. Set `license.dependencies` to `true` to check the gems that they depend on as well. The report then names the gem that brings in the other one:

```text
[DANGER] some_gem (license-violation)
  ├─ license not in allowed list: GPL-3.0 (the gem also names Ruby, which is allowed)
  └─ installed through rails -> actionpack -> some_gem
  → Replace the gem, add the license to license.allowed, or accept it for this gem only with overrides.some_gem.ignore: [license]
```

Names are compared loosely, so "The MIT License" matches `MIT`, and "Apache 2" matches `Apache-2.0`. A gem with several licenses must have all of them on the list. For an SPDX expression such as `MIT OR GPL-3.0`, one of them is enough. If the gemspec of a gem declares no license, gemxray reads the license file in the gem and recognizes the texts of MIT, Apache-2.0, BSD, ISC, MPL-2.0, and WTFPL. The license is unknown if the file has another text or adds conditions, such as a limit on commercial use. Gems from a `path:` in the project are skipped. For a gem from GitHub, gemxray reads the gemspec at the locked commit.

**Severity.** `danger` for a license that is not on the list. `warning` for an unknown license, or `danger` when `license.deny_unknown` is `true`.

**What to do.** If the report says that a gem could not be read, run `bundle install` first, because gemxray reads installed gems without a network. Otherwise, check the license in the gem's repository. Then add it to the list, silence the finding, or replace the gem.

## deprecated

Reports a gem when one of these is true:

- The locked version was yanked from RubyGems.org. This includes gems that you only have as dependencies of others.
- The message that the installed gem prints after installation says that it is deprecated.
- The README on GitHub announces the end of the project, for example with "This gem is deprecated" or "This project is no longer maintained". The report quotes the notice, which often names a replacement.
- The gem ended and continues under another name, or another gem replaced it, such as `factory_girl` and `sentry-raven`. gemxray comes with a list of these gems and names the new one.

**Severity.** `danger` for a yanked version, otherwise `warning`.

**What to do.** Update a yanked version soon, because a fresh `bundle install` fails without it. For a deprecated gem, use the replacement that the report names, or look for one that its author suggests.

## archive

Reports a gem whose source repository on GitHub is archived. Such a gem gets no more fixes from that repository.

**Severity.** `warning`.

**What to do.** Look for a fork or an alternative. If the project moved, [tell gemxray where](../configuration/#archive).

## unmaintained

Reports a gem whose GitHub repository had no push and no release in the last 730 days. If the gem names no GitHub repository, or the repository no longer exists, the date of the last release on RubyGems.org decides.

**Severity.** `warning`.

**What to do.** Decide whether the gem is finished or abandoned. A small, stable gem may need no changes. Change the period with [`unmaintained.threshold_days`](../configuration/#unmaintained).

`archive` and `unmaintained` find the repository through the links that the gem publishes. `archive` skips gems that are not on GitHub.
