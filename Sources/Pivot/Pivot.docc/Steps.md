# The steps of a definition

What each step does, and what it is called in the JSON form.

## Overview

The steps always run in the order of this page, whatever the order in the JSON. Each is optional. A step can use every column that exists at that point, those of the source and those of earlier steps.

In the tables, a member in *italics* can be left out.

### Columns into rows: unpivot

```json
{"version": 1,
 "unpivot": {"columns": ["2024", {"column": "2025", "as": "this year"}],
             "name": "year", "value": "sales"},
 "select": ["product", "year", "sales"]}
```

Each source row becomes one row per listed column. The other columns are repeated.

### Rows to keep: filter

| Test | Members |
|---|---|
| `equals`, `not-equals`, `less`, `at-most`, `greater`, `at-least` | `column`, `op`, `value` |
| `in` | `column`, `op`, `values` |
| `contains`: a text with this text somewhere in it | `column`, `op`, `value`, *`ignoreCase`* |
| `present`, `missing` | `column`, `op` |
| One of several, all of several, the opposite | `{"any": […]}`, `{"all": […]}`, `{"not": {…}}` |

A row has to meet every condition of the list. One without a value meets only `missing` and `not-equals`. `contains` on a value that isn't a text is an error. With `"ignoreCase": true`, letters are compared in lowercase one by one, so `Ä` finds `ä`, but `SS` doesn't find `ß`.

### New columns: derive

Every derivation has `as`, `op` and `column`.

| `op` | Gives | Further members |
|---|---|---|
| `bin` | The interval a number falls into | `edges`, or `width` with *`origin`*; *`closure`*, *`outside`*, *`lower`*, *`upper`* |
| `date-part` | `year`, `quarter`, `month`, `week` or `day`, or the recurring `month-of-year`, `week-of-year`, `day-of-year`, `day-of-month`, `weekday`, `hour` | `part` |
| `days-since` | Whole days since another date | `with`: a column or `{"date": "2026-01-31"}` |
| `add`, `subtract`, `multiply`, `divide` | The result with another column or a number | `with` |
| `absolute` | The value without its sign | |
| `round` | The nearest multiple, or the next one `down` or `up`. `exact` refuses to round | `to`, *`rounding`* |
| `recode` | Other values for the ones listed | `values`, *`unlisted`*: `reject`, `keep` or `{"as": …}` |
| `join` | One text from several columns or a list | `separator`, *`with`* |
| `number` | The number a text holds | |

### One row per combination: groupBy and measures

Every measure has `as` and `op`, and a `column` that only `count` can do without. *`filter`* measures only some rows of the group. *`empty`* is the value of a group without values.

| `op` | Gives | Further members |
|---|---|---|
| `count`, `count-distinct` | How many rows or values, how many different values | |
| `sum`, `min`, `max` | Total, smallest, largest | |
| `mean` | The mean | *`weight`* |
| `first`, `last` | The value that comes first or last | `order` |
| `list` | The different values as an array | |
| `median` | The middle value | |
| `quantile` | The value below which a share of the values lies | `probability`, `method` |
| `variance`, `standard-deviation` | How far the values spread | `of`: `sample` or `population` |
| `lower-whisker`, `upper-whisker` | The outermost values of a box plot | `reach`, `method` |

`method` is `inverse-cdf-r1`, `weibull-r6` or `linear-r7`, see ``PivotDefinition/QuantileMethod``.

In place of both, `select` passes columns through row by row.

### Combinations that don't occur: complete

`"complete": ["month"]` adds the months between the first and the last. Bins and calendar periods run without gaps; other dimensions use the values that occur, or those you declare with `{"column": "size", "values": ["S", "M", "L"]}`. A completed row names no source rows.

### Rows into columns: pivot

```json
{"version": 1,
 "groupBy": ["region", "channel"],
 "measures": [{"as": "total", "op": "sum", "column": "amount"}],
 "pivot": {"rows": ["region"], "column": "channel", "value": "total",
           "values": ["Direct", "Partner"]}}
```

With `values`, the columns are the same whatever the data holds, and another value is an error.

### Across rows: calculate

Every calculation has `as`, `op` and `column`. *`within`* lists the columns that partition the rows, *`order`* puts them in sequence.

| `op` | Gives | Further members |
|---|---|---|
| `share` | Part of the total | |
| `cumulative` | The running total, or another *`function`*: `min`, `max`, `product`, `share` | |
| `rank` | The place | *`from`*: `largest` or `smallest`; *`ties`*: `skip`, `dense`, `mean`, `distinct` |
| `difference`, `ratio` | Compared with another value | `to`: `"previous"`, `{"previous": 12}`, `"first"`, `{"row": condition}` or `{"column": name}` |
| `window` | A moving `mean`, `sum`, `min`, `max`, `median` or `count` | `function`, *`preceding`*, *`following`*, *`partial`* |
| `smooth` | Exponential smoothing | `factor` |
| `normalize` | A common scale | `method`: `min-max`, `largest`, `z-score` with `of`, or `domains` with `domains` |
| `allocate` | Whole units by the largest remainder, or one per so much | `units`, or `unitSize` with `rounding` |
| `fill` | A value where there is none | `method`: `previous`, `next`, `linear`, or `value` with `value` |
| `add`, `subtract`, `multiply`, `divide`, `absolute`, `round` | As in `derive` | as there |

### Cut and order: having, top, sort, limit

`having` keeps result rows, with the tests of `filter`. `top` keeps the largest members of a dimension:

```json
{"version": 1,
 "groupBy": ["customer"],
 "measures": [{"as": "total", "op": "sum", "column": "amount"}],
 "calculate": [{"as": "share", "op": "share", "column": "total"}],
 "top": {"column": "customer", "count": 10, "by": "total",
         "others": "All others"},
 "sort": [{"column": "total", "order": "descending"}]}
```

Shares still refer to the whole. The measures of `others` are computed from the source rows, so its mean is a mean and not an average of averages. A `limit` needs a `sort`.

### Another shape: sequence and expand

`sequence` replaces the rows by the equal steps in which a value moved, however long each took. `expand` repeats each row as often as a column says, with a `position` and, if you like, a place on a `grid`.

### What to return: output

`"output": ["region", {"column": "total", "as": "sales"}]` chooses, orders and renames the columns.

`digits` is the number of significant digits of a division that doesn't come out even, see <doc:ExactNumbers>.
