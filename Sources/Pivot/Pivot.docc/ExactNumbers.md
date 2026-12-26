# Exact and large numbers

Why 0.1 + 0.2 is 0.3 here, how long a number may be, and when a result is rounded.

## Overview

`Pivot` computes with the decimal numbers that Swift-JSON reads. Nothing passes through a `Double`, so sums, differences, products, minima and maxima are exact.

### Large numbers

Most numbers fit into an `Int128` and are computed with it. Those that don't, or whose results don't, move to an arithmetic of any length without a loss and without a setting. A number can have up to 4,096 digits.

```swift
let largest = JSONNumber(integer: Int128.max)
let source = PivotSource(rows: [["n": .number(largest)], ["n": 1]])
let sum = PivotDefinition(measures: [.init("sum", .sum, of: "n")])
try sum.evaluate(source)[0, "sum"]
// 170141183460469231731687303715884105728
```

Swift-JSON takes any integer of the standard library, and gives it back or throws if it doesn't fit:

```swift
let total = try result[0, "total"]?.numberValue?.integer(as: Int128.self)
```

Identifiers beyond 2⁵³ often travel as text, because JavaScript would round them. The derivation `number` turns them back into numbers.

### Rounding

A division or a root that doesn't come out even is rounded to ``PivotDefinition/digits`` significant digits, by default 34, a half to the even digit. ``PivotResult/Column/isRounded`` then says so, also for columns computed from a rounded one.

If a drawing or another program reads the result as `Double`, 15 digits are enough. ``PivotDefinition/doubleDigits`` is that number: a decimal of that length survives the way into a `Double` and back.
