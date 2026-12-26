---
title: Severity and cleanup
description: How serious a finding is, and which gems clean and pr may remove.
order: 5
---

## Levels

| Level | Meaning |
| --- | --- |
| `danger` | Act on it. The gem is almost certainly unused, or it is vulnerable, yanked, or against your license rules. |
| `warning` | Review it. The gem is probably unnecessary or needs attention soon. |
| `info` | Good to know, for example an entry that limits the version of another gem's dependency, or a redundant gem that your project uses directly. |

A gem with several findings appears once, with the highest severity among them. Reports list the most severe gems first. Within a level, those with the highest CVSS score lead.

Use `--severity` to hide lower levels, and `--fail-on` to choose the level that fails a CI run.

## Cleanup candidates

`clean` and `pr` may remove a gem only if it has an `unused`, `redundant`, or `version` finding. From `version`, only entries that your Ruby or Rails version makes unnecessary count. All other findings are about gems that you still use.

| Command | Which candidates it removes |
| --- | --- |
| `gemxray clean` | Those you confirm |
| `gemxray clean --auto-fix` | Those with a `danger` cleanup finding, without asking |
| `gemxray pr` | Those with `danger` or `warning`, without asking |

All three respect `--only`, `--except`, and `--severity`.

## Automatic removal

`--auto-fix` is strict. A gem is removed only if its `unused`, `redundant`, or `version` finding is `danger`. A vulnerability or a license problem never causes a removal.

In practice, this means `unused` findings about gems outside the development and test groups, where gemxray sees no reason for doubt. When it has a doubt, the finding is a `warning` and the gem stays.

## Change a severity

Set the level of all findings about one gem in `.gemxray.yml`:

```yaml
overrides:
  sidekiq:
    severity: info
```
