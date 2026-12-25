# Changelog

## Unreleased

**New module `PivotSQLite`**, behind the trait `SQLite`

- `PivotDefinition.evaluate(_:in:limits:)` evaluates a definition on a table or view of a Swift-SQLite database. SQLite filters, groups, counts and adds up where that is exact, the rest runs in memory on the rows it has gathered. The result equals the one in memory.
- `SQLitePivotResult.keys(ofRow:in:)` finds the database rows behind a row of the result.

Without the trait nothing changes, and Swift-JSON stays the only dependency.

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
