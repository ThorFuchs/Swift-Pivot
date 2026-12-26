# ``PivotStatistics``

Densities, intervals, regressions and other estimates by named methods, and chains of definitions.

## Overview

What can't be computed exactly is kept apart from `Pivot`. A ``StatisticsDefinition`` takes the same source and returns the same kind of table:

```json
{"version": 1, "op": "density", "column": "minutes",
 "bandwidth": "silverman", "within": ["line"]}
```

```swift
import PivotStatistics

let estimate = try StatisticsDefinition(json: definition).evaluate(source)
estimate.table    // line, x, density
estimate.groups   // line, count, bandwidth
estimate.method   // "Gaussian kernel density, …", for a caption
```

A method is never picked for you. Bandwidth, level, quantile method, seed and the treatment of missing values are part of the definition or refused.

A ``PivotPipeline`` runs several definitions one after the other, exact steps and estimates, and leads the last table back to the original rows.

## Topics

### Essentials

- <doc:Methods>
- <doc:Pipelines>
- ``StatisticsDefinition``
- ``StatisticsResult``

### Chains of definitions

- ``PivotPipeline``
- ``PipelineResult``
