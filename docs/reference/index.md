---
title: Reference Guide
description: How to run gemxray, what each finding means, and every setting you can change.
order: 1
---

New to gemxray? Start with [Getting started](getting-started/). It takes you from installation to a smaller Gemfile.

| Chapter | Read it to |
| --- | --- |
| [Getting started](getting-started/) | Install gemxray, read your first report, and remove a gem. |
| [Commands](commands/) | Look up a command or an option. |
| [Analyzers](analyzers/) | Learn what each finding means and what to do about it. |
| [Severity and cleanup](severity/) | Know which gems `clean` and `pr` may remove. |
| [Configuration](configuration/) | Set defaults for a project and silence findings. |
| [Output formats](output/) | Read reports from a script. |
| [Continuous integration](ci/) | Run gemxray in GitHub Actions, GitLab, and other services. |
| [Troubleshooting](troubleshooting/) | Understand a warning or a finding that looks wrong. |

## At a glance

```console
$ gemxray scan                                  # report findings, change nothing
$ gemxray scan --only unused,redundant,version  # only gems that you can remove
$ gemxray scan --only security                  # only known vulnerabilities
$ gemxray scan --only version --rails 8.0       # gems that block an upgrade
$ gemxray clean --dry-run                       # preview what would be removed
$ gemxray clean                                 # choose what to remove
$ gemxray pr                                    # open a cleanup pull request
$ gemxray why redis                             # show what uses a gem
$ gemxray licenses                              # list the license of every gem
$ gemxray licenses --format cyclonedx           # write a software bill of materials (SBOM)
```

This guide writes `gemxray` for short. If gemxray is in your Gemfile, run `bundle exec gemxray` instead.
