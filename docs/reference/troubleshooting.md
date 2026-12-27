---
title: Troubleshooting
description: What to do about a warning, a slow scan, or a finding that looks wrong.
order: 9
---

## A gem I use is reported as unused

gemxray reads code without running it. It can miss a gem that is only used in one of these ways:

- in code that Ruby builds at run time, for example with `const_get`
- by a file in a directory that is left out, such as `vendor`
- by a program outside the project

If the report says that the gem could not be inspected, run `bundle install` and scan again. gemxray can download gems from RubyGems.org to inspect them. With a lockfile, it can also download them from public GitHub repositories, except from very large ones such as Rails. It does not download from a private server.

If the code is in a directory that gemxray leaves out, add it to `scan_dirs`. Otherwise keep the gem with an override:

```yaml
overrides:
  some_gem:
    ignore: [unused]
```

If gemxray should have noticed, please [report it](https://github.com/ydah/gemxray/issues) with the name of the gem and the line that uses it.

## A gem I do not use is not reported

Run [`gemxray why`](../commands/#why) with the name of the gem. It shows the lines that count as usage, or another reason, such as a setting that skips the gem.

A word in a list of names can count as well, because code can pass such a list to `require`. If none of the lines uses the gem, remove its entry from the Gemfile yourself.

## Results may be incomplete

When a request fails, gemxray continues and prints a warning to standard error. The most common reason is the request limit of GitHub, which is 60 per hour without a token.

```console
$ GITHUB_TOKEN=$(gh auth token) gemxray scan
```

The token needs no special permissions for public gems.

Behind a proxy, set `https_proxy`, and `no_proxy` for hosts that need none.

If your network only allows certain hosts, gemxray needs these. A scan sends the names and versions of gems, but never your code.

| Host | Used for |
| --- | --- |
| `index.rubygems.org`, `rubygems.org` | Versions, licenses, and the code of gems that are not installed |
| `codeload.github.com` | Vulnerability data, and the code of gems that come from GitHub |
| `raw.githubusercontent.com` | READMEs and gemspecs |
| `api.github.com` | `archive`, `unmaintained`, and the `pr` command |

These servers learn the names and versions of your public gems, and GitHub the names of their repositories. A scan does not send your code. gemxray does not look up gems from a private server or a local directory. Up to version 0.10.0, this only holds for a private server if there is a lockfile, so run `bundle lock` before you scan.

## The scan is slow

- The first scan downloads data. The next ones use the cache.
- Install the gems of the project with `bundle install`. gemxray then reads them from disk.
- Run fewer analyzers. `--only unused,redundant,version` needs no lookups on GitHub.

## A result is out of date

Responses about gems are kept for one day in `~/.gemxray/cache`, or not at all if gemxray cannot write to that directory. Get fresh data with:

```console
$ gemxray scan --no-cache
```

The code of gems stays longer, because a released version never changes. gemxray reads it again when the gem is installed again, but does not notice if you edit it. gemxray removes what it has not used for 30 days. You can delete the directory at any time.

## The Gemfile could not be evaluated

gemxray runs your Gemfile the way Bundler does. If that fails, for example because an environment variable is missing, it falls back to reading plain `gem` lines and prints a warning. Fix the error in the warning to get complete results.

## The wrong Ruby version is used

gemxray uses the first version that it finds in:

1. The Gemfile, if it has a line with an exact version, such as `ruby "3.4.9"`.
2. `.ruby-version`, `.tool-versions`, or `mise.toml`, in the directory of the project or above it in the Git repository.
3. The lockfile. It comes later because Bundler can leave an older version there after you update Ruby.
4. A `Dockerfile`, with a line such as `FROM ruby:3.4.9` or `ARG RUBY_VERSION=3.4.9`.

If none of them names a version, it uses the Ruby that runs gemxray. Set `ruby_version` in the settings or pass `--ruby`.

## pr stops with an error

| Message | What to do |
| --- | --- |
| `git worktree must be clean before creating a cleanup PR` | Commit or stash your changes, including untracked files. |
| `no PR candidates were found` | There is nothing to remove with the current filters. |
| `set GH_TOKEN or GITHUB_TOKEN to use the GitHub API instead` | Log in with `gh auth login`, or set a token. |
