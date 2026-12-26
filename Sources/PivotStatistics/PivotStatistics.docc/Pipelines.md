# Chains of definitions

Compute first and estimate afterwards, or the other way round, as one value with one JSON form.

## Overview

Some questions need more than one pass: the difference within each matched pair, and then the mean difference with its interval. A ``PivotPipeline`` runs definitions one after the other, each on the table of the one before:

```json
{"version": 1,
 "digits": 15,
 "steps": [
   {"pivot": {"groupBy": ["pair"],
              "measures": [
                {"as": "before", "op": "sum", "column": "value",
                 "filter": [{"column": "time", "op": "equals", "value": "before"}]},
                {"as": "after", "op": "sum", "column": "value",
                 "filter": [{"column": "time", "op": "equals", "value": "after"}]}],
              "calculate": [{"as": "change", "op": "subtract",
                             "column": "after", "with": "before"}]}},
   {"statistics": {"op": "interval", "column": "change",
                   "method": "mean-t", "level": 0.95}}]}
```

```swift
let pipeline = try PivotPipeline(json: json)
let result = try pipeline.evaluate(source)
result.table                      // the interval, its rows name rows of source
result.steps[0].table             // the change of every pair
```

``PivotPipeline/digits`` is an upper bound for every step. 15 is what a `Double` keeps, and enough for a drawing.

A definition inside a pipeline doesn't need its own `version`. If a step fails, the path of the error starts with it: `steps[1].statistics.column`.

The JSON form is described by [a schema](https://thorfuchs.github.io/Swift-Pivot/pipeline.schema.json), and the promises of `Pivot` for its own JSON form hold here too.
