# The documentation site

`https://thorfuchs.github.io/Swift-Pivot/` has a landing page and the DocC documentation of the three products. It always documents the newest stable release, built from that release's tag. A pull request gets a checked preview that isn't published.

| Path | Comes from |
|---|---|
| `/Swift-Pivot/` | `Docs/Site`. The tables on it are computed by the documented commit, through `Examples/QuickStart` |
| `/Swift-Pivot/<Module>/documentation/<module>/` | `Sources/<Module>/<Module>.docc` and the documentation comments |
| `/Swift-Pivot/pipeline.schema.json` | `Schema/pipeline.schema.json`, whose `$id` is this address |
| `/Swift-Pivot/recipes.json` | `Examples/recipes.json` |
| `/Swift-Pivot/build-info.json` | version, tag, commit and routes of the build |

## Turning on GitHub Pages, once

1. *Settings → Pages → Source*: **GitHub Actions**.
2. *Actions → Documentation site → Run workflow* on `main` publishes the current stable release. After that, *Release* does it.

A release published by hand runs from its tag. For that, add a tag rule `*.*.*` under *Settings → Environments → `github-pages`*.

## When it runs

| Event | Builds | Publishes |
|---|---|---|
| Pull request that touches sources, documentation, examples or the schema | its head, as the artifact `docs-site-preview-<commit>` | no |
| Run by the release workflow, or by hand from `main` | the newest stable release | yes |
| A release published by hand | the same, if it is the newest stable one | yes |

A release that a workflow creates with its own token starts no other workflow. That is why *Release* starts this one itself.

A failed check keeps the last good site. Just before publishing, the deploy job makes sure that its build is still the newest stable release.

## Checks

The build fails if a public declaration lacks a documentation comment, if DocC warns, if an example doesn't compile or evaluate, or if `check-site.py` finds a broken link, a wrong version or a path of the build machine. `test_docs_site.py` tests which event publishes what.

## Locally

```sh
bash Scripts/Docs/site.sh --out /tmp/site
python3 Scripts/Docs/serve.py /tmp/site      # http://localhost:8000/Swift-Pivot/
```

The scripts are adapted from [Swift-Math-Engine](https://github.com/ThorFuchs/Swift-Math-Engine).
