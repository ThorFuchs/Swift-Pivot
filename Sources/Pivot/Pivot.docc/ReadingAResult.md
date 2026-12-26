# Reading a result

What a result says besides its values: source rows, units, additivity and what is missing.

## Overview

### Where a row comes from

``PivotResult/Row/sourceRows`` lists the positions of the source rows behind a row, for a tooltip, a selection or a check. A completed combination has none.

To evaluate a result again, make a source of it. The second result then names rows of the first one, and ``PivotResult/tracing(through:)`` leads back to the original:

```swift
let monthly = try perMonth.evaluate(source)
let mean = try overAll.evaluate(PivotSource(monthly))
mean.tracing(through: monthly).rows[0].sourceRows   // rows of source
```

`PivotPipeline` in the module `PivotStatistics` does this for a chain of definitions.

### No value, null and 0

A missing member, `null` and 0 are three different things. In ``PivotResult/Row/values``, `nil` stands for no value. An empty group has the count 0 and no sum, unless the measure declares `empty`.

### Whether values add up

``PivotResult/Column/isAdditive`` says whether a total of the column means something, which a stacked chart, for example, has to know. Counts add up. Means, distinct counts, minima and maxima don't. A sum adds up if its source column is declared as additive.

A definition that adds what doesn't add up is refused with ``PivotError/Code/notAdditive``: the sum of a column declared as not additive, the share of a mean, or a sum over kilometres and hours that `unpivot` put into one column.

### Order

Groups appear in the order of their first row until a step sorts or completes them. The same rows in the same order always give the same result.

### Dates

Dates are read as written, `2026-01-31` with or without a time. No time zone is applied: a time that belongs to another day elsewhere stays on the day it says.
