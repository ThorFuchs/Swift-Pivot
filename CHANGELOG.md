# Changelog

## 0.1.0

First release.

- `PivotDefinition` describes a table: `filter`, `derive`, `groupBy`, `measures`, `select`, `complete`, `calculate`, `having`, `top`, `sort` and `limit`. It reads and writes JSON.
- `PivotSource` takes rows as JSON objects, with a unit and additivity per column.
- `PivotResult` has exact decimal numbers, and every row names the source rows it came from.
- Errors name the place in the definition and the source row.

Everything runs in memory. The JSON form of a definition can still change in a minor version before 1.0.
