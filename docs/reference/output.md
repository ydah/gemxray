---
title: Output formats
description: Choose a report for people, scripts, or pull requests.
order: 7
---

Select a format with `--format` or the `format` setting.

| Format | Use it for |
| --- | --- |
| `terminal` | Reading the report yourself. This is the default. |
| `json` | Scripts and other tools. |
| `yaml` | The same data as `json`, in YAML. |
| `markdown` | [Comments on pull requests](../ci/#comment-on-the-pull-request) and other pages. |
| `github` | Annotations in GitHub Actions. |
| `sarif` | GitHub code scanning and other tools that import SARIF. |
| `gitlab` | [Merge requests in GitLab](../ci/#gitlab). |
| `junit` | [Test results in CircleCI, Jenkins, and others](../ci/#other-ci-services). |
| `overrides` | Settings that ignore the current findings. |

The report goes to standard output. Warnings about the run itself, such as a failed request, go to standard error.

In a terminal, severities have colors. Set the environment variable `NO_COLOR` to turn them off. Reports written to a file or a pipe are always plain text.

## JSON and YAML

```console
$ gemxray scan --only security --format json
```

```json
{
  "version": "0.7.0",
  "ruby_version": "3.4.9",
  "rails_version": "8.1.4.1",
  "scanned_at": "2026-12-23T23:28:22+09:00",
  "results": [
    {
      "gem_name": "rubyzip",
      "severity": "danger",
      "reasons": [
        {
          "type": "security_vulnerability",
          "detail": "rubyzip 3.7.1 is affected by GHSA-fmhr-2h97-2qjq (…), CVSS 7.5 high; patched versions: >= 3.9.0",
          "cvss": 7.5
        }
      ],
      "gemfile_path": "/app/Gemfile",
      "gemfile_line": 10,
      "gemfile_locations": [{ "path": "/app/Gemfile", "line": 10, "end_line": 10 }],
      "gemfile_group": null,
      "suggestion": "Update rubyzip to 3.9.0, the lowest listed version without known vulnerabilities: bundle update --conservative rubyzip"
    }
  ],
  "summary": { "total": 1, "danger": 1, "warning": 0, "info": 0 },
  "warnings": []
}
```

`gemfile_path` and `gemfile_line` are `null` for a gem that is not in the Gemfile. For a vulnerability of Ruby itself, they name the file that sets its version, such as `.ruby-version`. `gemfile_locations` lists all entries of a gem that is declared more than once, and the last line of each. `cvss` is only there if the vulnerability has a score. A reason of the type `missing` has the `path` and, if known, the `line` of the code that needs the gem. `warnings` repeats what was printed to standard error.

To list the names of all gems that need action:

```console
$ gemxray scan --format json | jq -r '.results[] | select(.severity == "danger") | .gem_name'
```

To list the critical vulnerabilities:

```console
$ gemxray scan --only security --format json | jq -r '.results[].reasons[] | select(.cvss >= 9) | .detail'
```

### Reason types

| Type | Analyzer |
| --- | --- |
| `unused`, `unused_dependency`, `development_only` | `unused` |
| `redundant` | `redundant` |
| `version_redundant`, `upgrade_blocked` | `version` |
| `missing` | `missing` |
| `security_vulnerability`, `end_of_life` | `security` |
| `license_unknown`, `license_violation` | `license` |
| `deprecated_yanked`, `deprecated_post_install_message`, `deprecated_readme`, `deprecated_replaced` | `deprecated` |
| `archived` | `archive` |
| `unmaintained` | `unmaintained` |

## GitHub annotations

`--format github` prints one [workflow command](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-commands) per finding. GitHub shows it on the line of the Gemfile, or on the line of the code that needs a `missing` gem if the Gemfile does not have it. In GitHub Actions, gemxray also adds a table with all findings to the [job summary](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-commands#adding-a-job-summary).

```text
::error file=Gemfile,line=12,endLine=12,title=rrule (unused)::no require or constant reference was found in the scanned code%0AConsider removing this entry from Gemfile
```

[Continuous integration](../ci/) has a complete workflow.

## SARIF

`--format sarif` prints the findings in [SARIF 2.1.0](https://docs.oasis-open.org/sarif/sarif/v2.1.0/sarif-v2.1.0.html), a format that many tools can import. Findings about a gem that is not in the Gemfile are reported on its first line, or on the line of the code that needs a `missing` gem.

[GitHub code scanning](../ci/#github-code-scanning) shows how to upload the report.

## Overrides

`--format overrides` turns the current findings into settings that ignore them. Use it to start with a clean report in an existing project:

```console
$ gemxray scan --format overrides >> .gemxray.yml
```

```yaml
overrides:
  nokogiri:
    ignore:
    - unused
    - redundant
```

From then on, a scan reports only what is new. If your file already has `overrides`, the output repeats them. Delete the old block after you add the new one.

Vulnerabilities are never ignored. The output lists them as comments, so that you can update those gems.
