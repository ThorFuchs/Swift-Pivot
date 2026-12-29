# ``PivotColumnar``

Evaluates a definition on Parquet files or a table of DuckDB, without loading the rows.

## Overview

The module is behind the package trait `Columnar`. Without the trait it is empty, and SwiftPM doesn't resolve [Swift-Columnar](https://github.com/ThorFuchs/Swift-Columnar), which compiles DuckDB from source.

```swift
import PivotColumnar

let orders = ColumnarPivotSource(
    parquet: ["/data/orders.parquet"],
    columns: [.init("amount", unit: "EUR", isAdditive: true)])
let result = try await definition.evaluate(orders, in: engine)

// The same PivotResult as in memory, digit for digit
result.table
// How many rows left the database
result.rowsRead
// The positions in the file of the rows behind the first row
try await result.keys(ofRow: 0, in: engine)
```

### Who does the work

DuckDB filters, groups, counts and finds the smallest and largest value. It also adds up where that is exact: integers, `DECIMAL`, and a `DOUBLE` or `FLOAT` with up to six decimals below 10⁹. Everything else runs in memory on rows that DuckDB has gathered, one per combination of the values that matter: all sales of a day for a total per month, all equal amounts for a median.

The tests evaluate thousands of random definitions both ways and expect equal tables, source rows and errors.

### Limits

`limits.sourceRows` bounds the rows that leave the database, not those of the source. A definition that needs more is refused with the columns that cause it. That happens with `select`, with `unpivot`, and with a median or bins over millions of different values. The memory limit of the engine holds as well.

An evaluation takes several statements. No other statement of the same engine comes between them, but an engine that shares the database could change a table meanwhile. Parquet files don't change.

### Types

| DuckDB | JSON |
|---|---|
| Integers up to `HUGEINT`, `DECIMAL` | The number. 12.10 is 12.1 |
| `DOUBLE`, `FLOAT` | The shortest decimal that names it, so 0.1 is one tenth |
| `VARCHAR`, `ENUM`, `UUID`, `TIME`, `JSON` | The text |
| `DATE` | `2026-01-31` |
| `TIMESTAMP` | `2026-01-31T09:30:00`, with a fraction if there is one |
| `TIMESTAMP WITH TIME ZONE` | `2026-01-31T09:30:00+00:00`, always in UTC |

A condition compares with these texts. `less` than `2026-02` is all of January and before, and a whole date or time in the form of the table is compared without writing the texts.

Lists, structs, bytes, infinite numbers, `NaN` and dates before year 1 are refused where their value is needed.

### Row numbers and views

The key of a row in Parquet files is its position, from 0 and across all files in their order. In a table it is the rowid. A view needs a ``ColumnarPivotSource/key``, a column with a different integer in every row. A view is also the way to join tables.

## Topics

### Essentials

- ``ColumnarPivotSource``
- ``ColumnarPivotResult``
