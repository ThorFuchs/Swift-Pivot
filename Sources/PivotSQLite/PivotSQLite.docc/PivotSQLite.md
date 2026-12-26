# ``PivotSQLite``

Evaluates a definition on a table of a SQLite database, without loading the table.

## Overview

The module is behind the package trait `SQLite`. Without the trait it is empty, and SwiftPM doesn't resolve [Swift-SQLite](https://github.com/ThorFuchs/Swift-SQLite).

```swift
import PivotSQLite

let orders = SQLitePivotSource(
    table: "orders",
    columns: [.init("amount", unit: "EUR", isAdditive: true)])
let result = try await definition.evaluate(orders, in: database)

// The same PivotResult as in memory, digit for digit
result.table
// How many rows left the database
result.rowsRead
// The rowids behind the first row
try await result.keys(ofRow: 0, in: database)
```

### Who does the work

SQLite filters, groups, counts and finds the smallest and largest value. It also adds up where that is exact, which includes a `REAL` with up to six decimals below 10⁹. Everything else runs in memory on rows that SQLite has gathered, one per combination of the values that matter: all sales of a day for a total per month, all equal amounts for a median. Everything is read from one snapshot.

The tests evaluate thousands of random definitions both ways and expect equal tables, source rows and errors.

### Limits

`limits.sourceRows` bounds the rows that leave the database, not those of the table. A definition that needs more is refused with the columns that cause it. That happens with `select`, with `unpivot`, and with a median or bins over millions of different values. The database's own result size holds as well.

### Types

- A `REAL` counts as the shortest decimal that names it, so 0.1 is one tenth.
- A `BLOB`, an infinite number or a text that isn't UTF-8 is refused where its value is needed.
- `less`, `greater` and their kind make SQLite check the column once for values of another type, because comparing those is an error. A `STRICT` table spares it that.

### Views and joins

A view needs a ``SQLitePivotSource/key``, a column with a different integer in every row. A view is also the way to join tables.

## Topics

### Essentials

- ``SQLitePivotSource``
- ``SQLitePivotResult``
