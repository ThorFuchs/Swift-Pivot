# The methods

What each estimate computes, which columns it returns and which choices it asks for.

## Overview

Every definition can have `within`, the columns that split the rows into groups, `output`, which chooses and renames columns, and `digits`.

| `op` | Methods | Returns |
|---|---|---|
| `density` | Gaussian kernel over `column`, or over `x` and `y`, with a `bandwidth` or the rule of `silverman` or `scott` | `x`, `density`, or `x`, `y`, `density` |
| `histogram` | Equal `bins`, as many as you say or by `sturges`, `scott` or `freedman-diaconis` | `lower`, `upper`, `count`, `share`, `density` |
| `interval` | `mean-t`, `prediction-t`, `mean-bootstrap`, `median-bootstrap`, `proportion-wilson` | `count`, `estimate`, `lower`, `upper` |
| `regression` | Least squares line, or a polynomial up to `degree` 5, with a `band` for the `mean` or a `prediction` | `x`, `estimate`, `lower`, `upper` |
| `loess` | Locally weighted lines over a `span`, robust by `iterations` | `x`, `estimate` |
| `correlation` | `pearson`, `spearman` or `kendall` for every pair of `columns` | `row`, `column`, `correlation`, `count` |
| `quantile` | Two distributions at the same probabilities, `against` the `normal` one, another column or another group | `probability`, `x`, `y` |
| `roc` | How well a `score` tells the `positive` `label` from all others | `order`, `threshold`, `false-positive-rate`, `true-positive-rate`, `precision` |
| `sampling` | `frames` drawn by `bootstrap`, `subsample` or from a fitted `normal` distribution | `frame`, `value` |

``StatisticsResult/groups`` has one row per group with what was fitted: `bandwidth`, `slope` and `intercept`, or `area-under-curve`, for example.

### Beyond the data

A regression continues beyond the data where you say `at` which places:

```json
{"version": 1, "op": "regression", "x": "year", "y": "pupils",
 "at": [2025, 2026, 2027], "band": "prediction", "level": 0.8}
```

### Missing values

Rows without a value are left out and counted in ``StatisticsResult/rowsWithoutValue``. A correlation asks for a rule, because leaving out rows per pair and leaving them out altogether give different numbers.

### How far to trust the numbers

The estimates are computed with `Double` and rounded to 12 significant digits, because beyond about 13 platforms differ. The tests compare them with SciPy, NumPy, statsmodels and scikit-learn to 11 digits. A seed gives the same draws on every platform.
