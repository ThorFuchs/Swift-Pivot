# Swift-Pivot

Turns rows into the table a chart or a pivot view needs: filter, bins and calendar periods, dimensions and measures, quantiles, shares, moving windows, ranks, Top-K, and columns into rows and back. Once, exactly, and with the way back to the source rows. A second module estimates densities, intervals and regressions with named methods, a third one lets SQLite do the work.

**Status:** before 1.0. The JSON form of a definition can still change in a minor version, see the [changelog](CHANGELOG.md).

```swift
.package(url: "https://github.com/ThorFuchs/Swift-Pivot.git", from: "0.2.0")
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
| `unpivot` | Turns columns into rows, with the column's name and its value |
| `filter` | Keeps rows: `equals`, `not-equals`, `less`, `at-most`, `greater`, `at-least`, `in`, `present`, `missing`, joined by `any`, `all` and `not` |
| `derive` | Adds a column: `bin` by `edges` or `width`; `date-part` for a `year`, `quarter`, `month`, `week`, `day`, or the recurring `month-of-year`, `weekday`, `hour`; `add`, `subtract`, `multiply`, `divide` with another column or a constant |
| `groupBy`, `measures` | One row per combination, with `count`, `count-distinct`, `sum`, `mean` (also by `weight`), `min`, `max`, `median`, `quantile`, `variance`, `standard-deviation`, `lower-whisker`, `upper-whisker` |
| `select` | Instead of grouping: passes columns through row by row |
| `complete` | Adds the combinations that don't occur, within declared values or gapless bins and periods |
| `pivot` | Turns the values of one dimension into columns |
| `calculate` | Across result rows, each `within` a partition: see below |
| `having` | Keeps result rows, with the tests of `filter` |
| `top` | The largest members of a dimension. `others` gathers the rest under a label |
| `sort`, `limit` | Order and cut. A limit without an order is refused |
| `sequence` | Replaces the rows by the equal steps in which a value moved, however long each took |
| `expand` | Repeats a row as often as a column says, with a position and a place on a grid |
| `output` | Chooses, orders and renames the columns |

`calculate` knows:

| Operation | Gives |
|---|---|
| `share`, `cumulative`, `rank` | Part of the total, running total, place |
| `difference`, `ratio` | Compared `to` the `"previous"` row, the `"first"`, `{"previous": 12}` rows back, a `{"row": condition}` or another `{"column": name}` |
| `window` | A moving `mean`, `sum`, `min`, `max`, `median` or `count` over `preceding` and `following` rows |
| `normalize` | A common scale: `min-max`, `largest`, `z-score`, or declared `domains`, which may run backwards |
| `allocate` | Whole `units` by the largest remainder, or one unit per `unitSize` with a named rounding |

[Examples/recipes.json](Examples/recipes.json) has tested definitions for 20 diagram types, from the radar chart to the forecast with its interval.

## Estimates

What can't be exact is a module of its own, `PivotStatistics`. It takes the same source and returns the same kind of table:

```json
{"version": 1, "op": "density", "column": "minutes", "bandwidth": "silverman", "within": ["line"]}
```

```swift
import PivotStatistics

let estimate = try StatisticsDefinition(json: definition).evaluate(source)
estimate.table    // line, x, density: every line over the same places
estimate.groups   // line, count, bandwidth
estimate.method   // "Gaussian kernel density, bandwidth by Silverman's rule"
```

| `op` | Methods |
|---|---|
| `density` | Gaussian kernel over one column or two (`x`, `y`), with a bandwidth or the rule of `silverman` or `scott`. Optional `weight`, and a fitted normal distribution as `reference` |
| `interval` | `mean-t`, `prediction-t`, `mean-bootstrap`, `median-bootstrap`, `proportion-wilson` |
| `regression` | Least squares line, with a band for the `mean` or a `prediction`. With `at` it continues beyond the data |
| `quantile` | Two distributions at the same probabilities, `against` the normal one, another column or another group |
| `correlation` | `pearson` or `spearman` for every pair of columns, with a declared rule for missing values |
| `sampling` | Frames drawn by `bootstrap`, `subsample` or from a fitted `normal` distribution |

A method is never picked for you: bandwidth, level, quantile method, seed and the treatment of missing values are part of the definition or refused. The tests compare the results with SciPy and NumPy. Numbers have 12 significant digits, because beyond that platforms differ. A seed always gives the same draws.

To estimate from an evaluated table, pass `PivotSource(result)`; `tracing(through: result)` then leads back to the original rows.

## Straight from SQLite

The module `PivotSQLite` evaluates the same definition on a table or view of a [Swift-SQLite](https://github.com/ThorFuchs/Swift-SQLite) database, without loading the table:

```swift
.package(url: "https://github.com/ThorFuchs/Swift-Pivot.git", from: "0.3.0", traits: ["SQLite"])
```

```swift
import PivotSQLite

let orders = SQLitePivotSource(table: "orders", columns: [.init("amount", unit: "EUR", isAdditive: true)])
let result = try await definition.evaluate(orders, in: database)
result.table                                    // the same PivotResult, digit for digit
result.rowsRead                                 // how many rows left the database
try await result.keys(ofRow: 0, in: database)   // the rowids behind the first row
```

SQLite filters, groups, counts and finds the smallest and largest value. It also adds up where that is exact, which includes a `REAL` with up to six decimals below 10⁹. Everything else runs in memory on rows that SQLite has gathered, one per combination of the values that matter: all sales of a day for a total per month, all equal amounts for a median. The tests evaluate thousands of random definitions both ways and expect equal tables, source rows and errors. On a Linux machine with four cores, an exact sum in 192 groups took 0.9 s over a million rows and, with an index over the three columns, 1.9 s over ten million.

- `limits.sourceRows` bounds the rows that leave the database, not those of the table. A definition that needs more is refused with the columns that cause it. That happens with `select`, with `unpivot`, and with a median or bins over millions of different values. The database's own result size (`hardMaxResultBytes`, 16 MiB by default) holds as well.
- A `REAL` counts as the shortest decimal that names it, so 0.1 is one tenth. A `BLOB`, an infinite number or a text that isn't UTF-8 is refused where its value is needed.
- `less`, `greater` and their kind make SQLite check the column once for values of another type, because comparing those is an error. A `STRICT` table spares it that.
- A view needs a `key`, a column with a different integer in every row. This is also the way to join tables.
- Without the trait the module is empty, and SwiftPM doesn't resolve Swift-SQLite. With it, macOS, iOS and Linux are supported.

## What you can rely on

- **Exact numbers.** 0.1 + 0.2 is 0.3, and integers beyond 2^53 survive. Only a division or a root that doesn't come out even is rounded, to 34 significant digits unless `digits` says otherwise. The result column then says `isRounded`.
- **Every row names its source rows.** Completed rows name none.
- **Missing, `null` and 0 stay apart.** An empty group has the count 0 and no sum, unless the measure declares `empty`.
- **Additivity travels along.** Counts add up; means, distinct counts, minima and maxima don't. A sum adds up if its source column does. Summing a column declared as not additive is refused, and so is a share of a mean or a sum over kilometres and hours that `unpivot` put into one column.
- **Top-K doesn't change shares.** They refer to the whole. The measures of `others` are computed from the source rows, so its mean is a mean and not an average of averages.
- **Nothing is skipped silently.** Text in a sum, a value beyond the bins, an impossible date or an unknown column is a `PivotError` with its place in the definition and the source row.
- **Stable order.** Groups appear in the order of their first row until something sorts or completes them.

Dates are read as written, `2026-01-31` with or without a time. No time zone is applied.

## Not there yet

- Adapters for other databases than SQLite.
- Joining two tables in a definition. With SQLite, a view can do it.
- Fits other than a straight line and the normal distribution.

## Development

Swift 6.2 or later. The only dependency is [Swift-JSON](https://github.com/ThorFuchs/Swift-JSON), and Swift-SQLite with the trait.

```sh
swift test
swift test --traits SQLite
```

`Scripts/statistics-reference.py` writes the numbers of SciPy and NumPy that the tests compare with. It's only needed to add a case.

To release, merge a pull request that changes `VERSION` and adds the section to `CHANGELOG.md`. The workflow *Release* then creates the tag and the GitHub release. Tags are never moved or deleted.

Apache License 2.0.
