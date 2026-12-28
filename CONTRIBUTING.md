# Contributing

Bug reports, proposals and pull requests are welcome as [issues](https://github.com/ThorFuchs/Swift-Pivot/issues) and pull requests against `main`. For a security problem, follow [SECURITY.md](SECURITY.md).

A report is easiest to act on with the definition as JSON, a few rows, and the table you expected.

## Checks

You need Swift 6.2 or later. CI runs these on Linux and macOS:

| Check | Command |
|---|---|
| Tests | `swift test` |
| Tests with SQLite | `swift test --traits SQLite` |
| Tests with DuckDB, which it compiles first | `swift test --traits Columnar --filter PivotColumnarTests` |
| Recipes against the diagram catalogue | `RECIPE_OUTPUT=/tmp swift test --filter recipesRun`, then `python3 Scripts/check-recipes.py /tmp/results.json path/to/Swift-Diagram-Catalog` |
| Shared calculations, without Swift | `python3 Scripts/check-calculations.py`, see [Docs/CALCULATIONS.md](Docs/CALCULATIONS.md) |
| Documentation site | `bash Scripts/Docs/site.sh --out /tmp/site`, see [Docs/DOCS-SITE.md](Docs/DOCS-SITE.md) |

`Scripts/statistics-reference.py` writes the reference numbers for `PivotStatistics` with SciPy, NumPy, statsmodels and scikit-learn. It's only needed to add a case.

## What a change has to keep

- **`Pivot` is exact.** What can't be exact belongs into `PivotStatistics`, with a named method and a reference to compare with.
- **No silent choice.** What changes the numbers is part of the definition. What can't be computed is a `PivotError` with its place and row.
- **Source rows.** Every row of a result names the rows it came from.
- **No diagrams.** The package knows tables. How they are drawn is for others to know.
- **The JSON form** stays readable within a major version. A new step or member goes into the parser, the writer, `Schema/pipeline.schema.json`, the page *The steps of a definition* and, if a database can do it, `PivotSQLite` and `PivotColumnar`. The tests compare parser and schema, and memory and the databases.
- **Few dependencies.** Swift-JSON, and Swift-SQLite and Swift-Columnar behind their traits.

Every public declaration has a documentation comment. Note what users see under *Unreleased* in [CHANGELOG.md](CHANGELOG.md).

## Releases

Merge a pull request that changes `VERSION` and gives the version a section in `CHANGELOG.md`. The workflow *Release* creates the tag and the GitHub release. Tags are never moved or deleted.

Contributions are under the [Apache License 2.0](LICENSE).
