<!-- swift-banner:start -->
<h1 align="center" id="swift-pivot">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/ThorFuchs/Swift-Pivot/main/Docs/Identity/compact/dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/ThorFuchs/Swift-Pivot/main/Docs/Identity/compact/light.svg">
    <img alt="Swift Pivot" src="Docs/Identity/compact/light.png" width="100%">
  </picture>
</h1>
<!-- swift-banner:end -->

[![Release](https://img.shields.io/github/v/release/ThorFuchs/Swift-Pivot)](https://github.com/ThorFuchs/Swift-Pivot/releases/latest)
[![CI](https://github.com/ThorFuchs/Swift-Pivot/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/ThorFuchs/Swift-Pivot/actions/workflows/ci.yml)
[![Swift 6.2+](https://img.shields.io/badge/Swift-6.2%2B-F05138?logo=swift&logoColor=white)](Package.swift)
[![Platforms](https://img.shields.io/badge/platforms-macOS%2015%20%7C%20iOS%2018%20%7C%20Linux-blue.svg)](#install)
[![License: Apache-2.0](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)

**Turns rows into the table a chart or a pivot view needs. Exactly, and with the way back to the source rows.**

Filter, bins and calendar periods, dimensions and measures, shares, moving windows, ranks, Top-K, columns into rows and back. A second module estimates densities, intervals and regressions with named methods, a third one lets SQLite do the work. What to compute is a value with a JSON form that can be stored, shared and written by a language model.

[Documentation](https://thorfuchs.github.io/Swift-Pivot/) · [All steps](https://thorfuchs.github.io/Swift-Pivot/Pivot/documentation/pivot/steps/) · [Recipes](Examples/recipes.json) · [JSON Schema](Schema/pipeline.schema.json) · [Changelog](CHANGELOG.md) · [Contributing](CONTRIBUTING.md)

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

In Swift, from JSON or written out:

```swift
import JSON
import Pivot

let definition = PivotDefinition(
    groupBy: ["region", "channel"],
    measures: [.init("total", .sum, of: "amount")])

let source = try PivotSource(columns: [.init("amount", unit: "EUR", isAdditive: true)], json: rows)
let result = try definition.evaluate(source)
result.rows[0].sourceRows   // [0, 1]
try result.objects()        // [{"region": "North", "channel": "Direct", "total": 55}, …]
```

The package knows no diagrams. Whether four counted bins become a histogram or a table is decided by whoever asks for them.

## Install

```swift
.package(url: "https://github.com/ThorFuchs/Swift-Pivot.git", from: "1.1.1")
```

| Product | For |
|---|---|
| `Pivot` | Exact tables from a definition |
| `PivotStatistics` | Estimates, and chains of definitions |
| `PivotSQLite` | The same definitions on a SQLite table, with the trait `SQLite` |
| `PivotColumnar` | The same definitions on Parquet files or a table of DuckDB, with the trait `Columnar` |

Swift 6.2 or later, on macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2 and Linux. The only dependency is [Swift-JSON](https://github.com/ThorFuchs/Swift-JSON), and [Swift-SQLite](https://github.com/ThorFuchs/Swift-SQLite) or [Swift-Columnar](https://github.com/ThorFuchs/Swift-Columnar) with their traits.

## Steps

They always run in this order. Each is optional.

| Step | What it does |
|---|---|
| `unpivot` | Turns columns into rows, with the column's name and its value |
| `filter` | Keeps rows that meet conditions, joined by `any`, `all` and `not` |
| `derive` | Adds a column: a bin, a part of a date, the days since another date, arithmetic, rounding, other names for values, joined texts |
| `groupBy`, `measures` | One row per combination, with counts, sums, means, extremes, the first and last value, quantiles, spread, lists. A measure can have its own `filter` |
| `select` | Instead of grouping: passes columns through row by row |
| `complete` | Adds the combinations that don't occur, within declared values or gapless bins and periods |
| `pivot` | Turns the values of one dimension into columns |
| `calculate` | Across result rows, each `within` a partition: shares, running totals, ranks, differences and ratios, moving windows, smoothing, common scales, whole units, filled gaps, arithmetic |
| `having` | Keeps result rows |
| `top` | The largest members of a dimension. `others` gathers the rest under a label |
| `sort`, `limit` | Order and cut. A limit without an order is refused |
| `sequence` | Replaces the rows by the equal steps in which a value moved, however long each took |
| `expand` | Repeats a row as often as a column says, with a position and a place on a grid |
| `output` | Chooses, orders and renames the columns |

[The steps of a definition](Sources/Pivot/Pivot.docc/Steps.md) has every operation with its members. [Examples/recipes.json](Examples/recipes.json) has tested definitions for 40 diagram types, from the radar chart to the forecast with its interval. [Examples/calculations.json](Examples/calculations.json) has rows, definitions and expected results, source rows included, for checking another client against this package: [how to use them](Docs/CALCULATIONS.md).

## Estimates and chains

What can't be exact is a module of its own, `PivotStatistics`. It takes the same source and returns the same kind of table:

```json
{"version": 1, "op": "density", "column": "minutes", "bandwidth": "silverman", "within": ["line"]}
```

| `op` | Methods |
|---|---|
| `density` | Gaussian kernel over one column or two, with a bandwidth or the rule of `silverman` or `scott` |
| `histogram` | Equal bins, as many as you say or by `sturges`, `scott` or `freedman-diaconis` |
| `interval` | `mean-t`, `prediction-t`, `mean-bootstrap`, `median-bootstrap`, `proportion-wilson` |
| `regression` | Least squares line or polynomial, with a band for the `mean` or a `prediction`. With `at` it continues beyond the data |
| `loess` | Locally weighted lines, robust against outliers |
| `correlation` | `pearson`, `spearman` or `kendall` for every pair of columns, with a declared rule for missing values |
| `quantile` | Two distributions at the same probabilities, `against` the normal one, another column or another group |
| `roc` | How well a score tells two classes apart, with the area under the curve |
| `sampling` | Frames drawn by `bootstrap`, `subsample` or from a fitted `normal` distribution |

A method is never picked for you: bandwidth, level, quantile method, seed and the treatment of missing values are part of the definition or refused. The tests compare the results with SciPy, NumPy, statsmodels and scikit-learn.

A `PivotPipeline` runs several definitions one after the other, and leads the last table back to the original rows:

```json
{"version": 1,
 "digits": 15,
 "steps": [
   {"pivot": {"groupBy": ["store", "day"], "measures": [{"as": "sales", "op": "sum", "column": "amount"}]}},
   {"statistics": {"op": "interval", "column": "sales", "method": "mean-t", "level": 0.95, "within": ["store"]}}]}
```

The [JSON Schema](Schema/pipeline.schema.json) describes this form, for editors that complete definitions and for language models that write them.

## Straight from SQLite

`PivotSQLite` evaluates a definition on a table or view of a Swift-SQLite database, without loading the table:

```swift
.package(url: "https://github.com/ThorFuchs/Swift-Pivot.git", from: "1.0.0", traits: ["SQLite"])
```

```swift
import PivotSQLite

let orders = SQLitePivotSource(table: "orders", columns: [.init("amount", unit: "EUR", isAdditive: true)])
let result = try await definition.evaluate(orders, in: database)
result.table                                    // the same PivotResult, digit for digit
result.rowsRead                                 // how many rows left the database
try await result.keys(ofRow: 0, in: database)   // the rowids behind the first row
```

SQLite filters, groups, counts and adds up where that is exact. The rest runs in memory on the rows it has gathered. On a Linux machine with four cores, an exact sum in 192 groups took 0.9 s over a million rows and, with an index over the three columns, 1.9 s over ten million. [Its documentation](Sources/PivotSQLite/PivotSQLite.docc/PivotSQLite.md) has the limits and types.

## Straight from Parquet

`PivotColumnar` does the same with DuckDB, for Parquet files and tables of a [Swift-Columnar](https://github.com/ThorFuchs/Swift-Columnar) engine. It needs version 1.1.0 and the trait `Columnar`:

```swift
import PivotColumnar

let orders = ColumnarPivotSource(parquet: ["/data/orders.parquet"])
let result = try await definition.evaluate(orders, in: engine)
try await result.keys(ofRow: 0, in: engine)     // the positions in the file of the rows behind the first row
```

On a MacBook Pro with M1 Max, counts, exact sums and means in 6 groups took 0.13 s over a Parquet file of 20 million rows, and a total per month 0.09 s. The build compiles DuckDB from source, which takes minutes the first time. [Its documentation](Sources/PivotColumnar/PivotColumnar.docc/PivotColumnar.md) has the types and limits.

## What you can rely on

- **Exact numbers of any size.** 0.1 + 0.2 is 0.3. Integers are computed as `Int128`, and beyond it with up to 4,096 digits, without a setting. Only a division or a root that doesn't come out even is rounded, to 34 significant digits unless `digits` says otherwise. The result column then says `isRounded`.
- **Every row names its source rows.** Completed rows name none.
- **Missing, `null` and 0 stay apart.** An empty group has the count 0 and no sum, unless the measure declares `empty`.
- **Additivity travels along.** Counts add up; means, distinct counts, minima and maxima don't. Summing a column declared as not additive is refused, and so is a share of a mean or a sum over kilometres and hours that `unpivot` put into one column.
- **Top-K doesn't change shares.** They refer to the whole. The measures of `others` are computed from the source rows, so its mean is a mean and not an average of averages.
- **Nothing is skipped silently.** Text in a sum, a value beyond the bins, an impossible date or an unknown column is a `PivotError` with its place in the definition and the source row.
- **Definitions stay readable.** Until version 2, every definition that can be read today can be read, and gives the same table for the same rows. Minor versions can add steps, operations and enumeration cases, so a `switch` over them needs a `default`.

Dates are read as written, `2026-01-31` with or without a time. No time zone is applied.

## Not there yet

- Joining two tables in a definition. With a database, a view can do it.
- Adapters for other databases than SQLite and DuckDB.
- Seasonal decomposition, forecasting models beyond regression, and survival curves.

## Development

`swift test` runs the tests, [CONTRIBUTING.md](CONTRIBUTING.md) has the other checks. Report security problems as [SECURITY.md](SECURITY.md) says.

Apache License 2.0.
