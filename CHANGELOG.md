# Changelog

## Unreleased

## 1.1.1

Definitions of 1.1.0 give the same results.

- The package compiles with Swift 6.2, as documented.

## 1.1.0

Definitions of 1.0.0 give the same results.

- `filter`: the test `contains` keeps texts with a given text in them, with `"ignoreCase": true` whatever the case. In Swift it is `.contains(_:ignoresCase:)`. `PivotSQLite` tests it in the database; if the case doesn't matter and the column has letters beyond ASCII, in memory. `Condition.Test` has this new case, so a `switch` over it without a `default` needs it.
- New module `PivotColumnar`, behind the trait `Columnar`: `PivotDefinition.evaluate(_:in:limits:)` evaluates a definition on Parquet files or a table of a Swift-Columnar engine. DuckDB filters, groups, counts and adds up where that is exact, the rest runs in memory on the rows it has gathered. The result equals the one in memory, and `keys(ofRow:in:)` leads back to the rows of the files.
- `Examples/calculations.json`: rows, definitions and expected results for checking another client against this package, with the source rows of every result. `Scripts/check-calculations.py` derives them without Swift-Pivot. [Docs/CALCULATIONS.md](Docs/CALCULATIONS.md) says how to compare.

## 1.0.0

The JSON form and the Swift API are stable from here on: until version 2, every definition that can be read today can be read, and gives the same table for the same rows. Definitions of 0.2.0 give the same results, but some that were accepted by mistake are refused now, see below.

**New steps**

- `derive`: `absolute`, `round`, `days-since`, `recode`, `join`, `number`, and the date parts `day-of-month`, `day-of-year` and `week-of-year`.
- Measures: `first`, `last`, `list`, and a `filter` of their own.
- `calculate`: `add`, `subtract`, `multiply`, `divide`, `absolute`, `round`, `fill` and `smooth`. `cumulative` also gives the smallest, the largest, the product or the share so far. `rank` can start from the smallest value and has four ways to treat ties.

**Large numbers**

Numbers are computed as `Int128` where that is enough, and beyond it without a limit up to 4,096 digits. `Int128` values go in and out through Swift-JSON.

**`PivotStatistics`**

- Polynomials in `regression`, and `loess`, `histogram`, `roc` and Kendall's tau.
- `PivotPipeline` chains exact steps and estimates as one value with one JSON form, and leads the last table back to the original rows.
- A JSON Schema of the pipeline and the definitions, in `Schema/pipeline.schema.json`.

**New module `PivotSQLite`**, behind the trait `SQLite`

- `PivotDefinition.evaluate(_:in:limits:)` evaluates a definition on a table or view of a Swift-SQLite database. SQLite filters, groups, counts and adds up where that is exact, the rest runs in memory on the rows it has gathered. The result equals the one in memory.
- `SQLitePivotResult.keys(ofRow:in:)` finds the database rows behind a row of the result.

Without the trait nothing changes, and Swift-JSON stays the only dependency.

**Also**

- Recipes for 40 diagram types, checked against Swift-Diagram-Catalog.
- A [documentation website](https://thorfuchs.github.io/Swift-Pivot/), and a comment for every public declaration.

**What to change**

- `PivotError.Code` is a struct with static members, no longer an enum. A `switch` over it needs a `default`.
- `.rank` and `.cumulative` are now `.rank()` and `.cumulative()`.
- `Derivation.Operation`, `Measure.Operation`, `Calculation.Operation` and `StatisticsDefinition.Operation` have new cases, and later versions can add more.
- The parser refuses what it used to overlook, such as `edges` that aren't an array or a measure without its `column`.

## 0.2.0

Definitions of 0.1.0 can still be read. One gives a different result: `complete` for a `date-part` now lists every period from the first to the last in order, not only those that occur.

**New steps**

- `unpivot` and `pivot` turn columns into rows and back.
- `sequence` replaces rows by the equal steps in which a value moved.
- `expand` repeats rows, also on a grid. `output` chooses, orders and renames columns.
- `filter` and `having` join conditions by `any`, `all` and `not`.
- `derive` adds, subtracts, multiplies and divides columns, and knows `month-of-year`, `weekday` and `hour`.
- Measures: `median`, `quantile`, `variance`, `standard-deviation`, `lower-whisker`, `upper-whisker`, and a `weight` for `mean`.
- `calculate`: `ratio`, `window`, `normalize`, `allocate`. `difference` can compare with the first row, a chosen row, several rows back or another column.

**New module `PivotStatistics`**

Kernel densities, intervals, linear regression, matched quantiles, correlation and seeded sampling, each with a named method and checked against SciPy.

**Also**

- `PivotSource(result)` and `PivotResult.tracing(through:)` chain evaluations without losing the source rows.
- Divisions of long numbers are many times faster.
- `isRounded` now also says so when a column was computed from a rounded one.

**For Swift code**

- `Condition` is an enum. `Condition("a", .isEqual(1))` works as before, its members `column` and `test` are gone.
- `Measure.Operation` and `Calculation.Operation` have no `rawValue` and no `allCases` any more, use `name`. `.difference` is now `.difference(to: .previous())`.
- `PivotError.Code` has the new case `tooFewValues`.

## 0.1.0

First release.

- `PivotDefinition` describes a table: `filter`, `derive`, `groupBy`, `measures`, `select`, `complete`, `calculate`, `having`, `top`, `sort` and `limit`. It reads and writes JSON.
- `PivotSource` takes rows as JSON objects, with a unit and additivity per column.
- `PivotResult` has exact decimal numbers, and every row names the source rows it came from.
- Errors name the place in the definition and the source row.

Everything runs in memory. The JSON form of a definition can still change in a minor version before 1.0.
