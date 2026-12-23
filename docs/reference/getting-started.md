---
title: Getting started
description: Install gemxray, read your first report, and remove the gems you no longer need.
order: 2
---

## Install

gemxray needs Ruby 3.1 or later.

```console
$ gem install gemxray
```

To share one version with your team, add it to the Gemfile and run it as `bundle exec gemxray`:

```console
$ bundle add gemxray --group development
```

gemxray 0.4.0 lists itself as unused when it is in the Gemfile. You can ignore that finding.

## Scan the project

Run gemxray in the directory of your Gemfile. A scan never changes a file.

```console
$ gemxray scan
```

The first scan can take a while, because gemxray downloads vulnerability data and looks up your gems. Later scans use a cache that lasts one day.

To check whether your gems are archived or unmaintained, gemxray asks GitHub. Without a token, GitHub allows only 60 requests per hour. If you use the [GitHub CLI](https://cli.github.com/), pass its token:

```console
$ GITHUB_TOKEN=$(gh auth token) gemxray scan
```

## Read the report

Each finding starts with its severity, the name of the gem, and the analyzers that reported it. The place in the Gemfile comes last.

```text
[WARNING] nokogiri (unused + redundant) Gemfile:9
  ├─ no require or constant reference was found in the scanned code; verify manually because the gem extends other code, which a scan cannot trace
  └─ already installed as a dependency of rails (rails -> actionpack -> nokogiri)
```

This one has two reasons. The project does not refer to nokogiri itself, and rails installs it anyway. The words "verify manually" tell you that gemxray could not be sure.

A line that starts with an arrow says what to do:

```text
[WARNING] csv (missing)
  └─ app/services/export.rb requires "csv", which Ruby 3.4.9 only bundles as a gem and Gemfile.lock does not contain
  → Consider adding gem "csv" to Gemfile
```

[Analyzers](../analyzers/) explains every kind of finding.

## Remove gems

Preview the cleanup first. Nothing is written yet, whatever you answer.

```console
$ gemxray clean --dry-run
```

Then run it for real. gemxray asks about each gem, and only `y` or `yes` removes it.

```text
rrule (unused)
  - no require or constant reference was found in the scanned code
Remove rrule (danger)? [y/N]:
```

The previous Gemfile stays next to the new one as `Gemfile.bak`.

## Check the result

A scan reads code without running it. Ruby can load a gem in ways that leave no trace in the source, so confirm each cleanup:

1. Run `bundle install`.
2. Run your tests.
3. Start the application and try its main features.
4. Delete `Gemfile.bak` and commit.

## Keep what you decided

If you want to keep a gem that gemxray reports as unused, record that in `.gemxray.yml`:

```yaml
overrides:
  rqrcode:
    ignore: [unused]
```

The other analyzers still check the gem, so you still hear about vulnerabilities. See [Silence a finding](../configuration/#silence-a-finding).
