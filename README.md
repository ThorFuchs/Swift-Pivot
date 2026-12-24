# Swift-Pivot

Turns rows into the table a chart or a pivot view needs: filter, bins and calendar periods, dimensions and measures, shares, running totals, ranks, Top-K. Once, exactly, and with the way back to the source rows.

**Status:** before 1.0. The JSON form of a definition can still change in a minor version, see the [changelog](CHANGELOG.md).

```swift
.package(url: "https://github.com/ThorFuchs/Swift-Pivot.git", from: "0.1.0")
```

## One table, several views

```json
[{"region": "North", "channel": "Direct",  "amount": 19.90},
 {"region": "North", "channel": "Direct",  "amount": 35.10},
 {"region": "North", "channel": "Partner", "amount": 12.00},
 {"region": "South", "channel": "Direct",  "amount": 48.50},
 {"region": "South", "channel": "Partner", "amount": 0.10},
 {"region": "South", "channel": "Partner", "amount": 0.20}]
```

Total per region and channel, for grouped columns:

```json
{"version": 1,
 "groupBy": ["region", "channel"],
 "measures": [{"as": "total", "op": "sum", "column": "amount"}]}
```

| region | channel | total | source rows |
|---|---|---:|---|
| North | Direct | 55 | 0, 1 |
| North | Partner | 12 | 2 |
| South | Direct | 48.5 | 3 |
| South | Partner | 0.3 | 4, 5 |

Orders per price range, for a histogram:

```json
{"version": 1,
 "derive": [{"as": "bin", "op": "bin", "column": "amount", "edges": [0, 20, 40, 60, 80],
             "lower": "lower", "upper": "upper"}],
 "groupBy": ["bin"],
 "measures": [{"as": "count", "op": "count"}],
 "complete": ["bin"]}
```

| lower | upper | count | source rows |
|---:|---:|---:|---|
| 0 | 20 | 4 | 0, 2, 4, 5 |
| 20 | 40 | 1 | 1 |
| 40 | 60 | 1 | 3 |
| 60 | 80 | 0 | |

```swift
import JSON
import Pivot

let source = try PivotSource(columns: [.init("amount", unit: "EUR", isAdditive: true)], json: rows)
let result = try PivotDefinition(json: definition).evaluate(source)
result.rows[0].sourceRows   // [0, 1]
try result.objects()        // [{"region": "North", "channel": "Direct", "total": 55}, …]
```

The package knows no diagrams. Whether four counted bins become a histogram or a table is decided by whoever asks for them.

## Steps

They always run in this order. Each is optional.

| Step | What it does |
|---|---|
| `filter` | Keeps source rows: `equals`, `not-equals`, `less`, `at-most`, `greater`, `at-least`, `in`, `present`, `missing` |
| `derive` | Adds a column: `bin` by `edges` or `width`, `date-part` for `year`, `quarter`, `month`, `week` or `day` |
| `groupBy`, `measures` | One row per combination, with `count`, `count-distinct`, `sum`, `mean`, `min`, `max` |
| `select` | Instead of grouping: passes columns through row by row |
| `complete` | Adds the combinations that don't occur, within declared values or gapless bins |
| `calculate` | Across result rows: `share`, `cumulative`, `rank`, `difference`, each `within` a partition |
| `having` | Keeps result rows, with the tests of `filter` |
| `top` | The largest members of a dimension. `others` gathers the rest under a label |
| `sort`, `limit` | Order and cut. A limit without an order is refused |

## What you can rely on

- **Exact numbers.** 0.1 + 0.2 is 0.3, and integers beyond 2^53 survive. Only a division that doesn't come out even is rounded, to 34 significant digits unless `digits` says otherwise. The result column then says `isRounded`.
- **Every row names its source rows.** Completed rows name none.
- **Missing, `null` and 0 stay apart.** An empty group has the count 0 and no sum, unless the measure declares `empty`.
- **Additivity travels along.** Counts add up; means, distinct counts, minima and maxima don't. A sum adds up if its source column does. Summing a column declared as not additive is refused, and so is a share of a mean.
- **Top-K doesn't change shares.** They refer to the whole. The measures of `others` are computed from the source rows, so its mean is a mean and not an average of averages.
- **Nothing is skipped silently.** Text in a sum, a value beyond the bins, an impossible date or an unknown column is a `PivotError` with its place in the definition and the source row.
- **Stable order.** Groups appear in the order of their first row until something sorts or completes them.

Dates are read as written, `2026-01-31` with or without a time. No time zone is applied.

## Not there yet

- `median`, quantiles, density and regression. They need floating-point methods with a name and get a module of their own.
- `unpivot`, moving windows, ratios of two measures, normalisation, allocation of units.
- Conditions joined by *or*.
- An SQL adapter. Everything runs in memory, by default for up to a million rows.

## Development

Swift 6.2 or later. The only dependency is [Swift-JSON](https://github.com/ThorFuchs/Swift-JSON).

```sh
swift test
```

To release, merge a pull request that changes `VERSION` and adds the section to `CHANGELOG.md`. The workflow *Release* then creates the tag and the GitHub release. Tags are never moved or deleted.

Apache License 2.0.
