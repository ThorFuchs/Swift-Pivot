# ``Pivot``

Exact tables from rows, described by a definition that can be stored and shared.

## Overview

A chart, a report or a pivot view needs a small table, computed from many rows: total per region, orders per price range, the ten largest customers. `Pivot` computes it from a ``PivotDefinition``, a value with a JSON form that knows nothing about diagrams, databases or user interfaces.

```swift
import JSON
import Pivot

let rows = try JSON.parse("""
    [{"region": "North", "amount": 19.90},
     {"region": "North", "amount": 35.10},
     {"region": "South", "amount": 48.50}]
    """)
let definition = PivotDefinition(
    groupBy: ["region"],
    measures: [.init("total", .sum, of: "amount")])
let source = try PivotSource(
    columns: [.init("amount", unit: "EUR", isAdditive: true)], json: rows)
let result = try definition.evaluate(source)

result[0, "total"]          // 55
result.rows[0].sourceRows   // [0, 1]
result.columns[1].unit      // "EUR"
```

The same definition as JSON:

```json
{"version": 1,
 "groupBy": ["region"],
 "measures": [{"as": "total", "op": "sum", "column": "amount"}]}
```

Numbers are exact decimals, however long. Every row of the result names the source rows behind it. An evaluation returns a complete result or throws a ``PivotError`` that says where in the definition and in which row the mistake is.

Estimates such as densities, intervals and regressions are in the module `PivotStatistics`, which can also chain definitions. `PivotSQLite` evaluates a definition on a table of a SQLite database.

## Topics

### Essentials

- <doc:Steps>
- <doc:ReadingAResult>
- <doc:ExactNumbers>
- <doc:JSONForm>
- ``PivotDefinition``
- ``PivotSource``
- ``PivotResult``

### Limits and errors

- ``PivotLimits``
- ``PivotError``
