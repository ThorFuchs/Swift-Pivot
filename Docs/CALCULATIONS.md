# Shared calculations

[Examples/calculations.json](../Examples/calculations.json) has small tables, definitions and the results they have to give. Use it to check that an app, a service or another package gets the same numbers from the same rows. All data is made up.

| Example | Shows |
|---|---|
| `sum-by-region-and-channel`, `sum-of-everything` | Exact decimals: 12.10 + 7.90 = 20, and 39 in all |
| `mean-by-region` | 25/3 and 14/3 with the default of 34 digits |
| `mean-by-region-in-15-digits` | The same means, where the pipeline asks for 15 digits |
| `rows-as-written` | 12.10 stays 12.10, `null` stays `null` |
| `missing-quantity`, `only-a-missing-quantity` | A missing number is never 0 |
| `bins-of-a-width` | Negative values, two equal values, an empty bin and values on an edge |
| `bins-between-edges-closed-below`, `bins-between-edges-closed-above` | The same values between declared edges, with either closure |
| `density-of-quantities` | A Gaussian kernel with bandwidth 1 at 0, 1, … 6. The row without a quantity is left out |
| `sum-of-an-invalid-number`, `density-of-an-invalid-number` | A text among the numbers is an error with its row, not a gap |

## Reading the file

- `inputs`: the rows by name, and in `columns` what a `PivotSource` is told about them.
- `examples`: each names its `input`, has a `pipeline` in the form that `PivotPipeline(json:)` reads, a `derivation` for people, and `expected` or `expectedError`.
- `expected.rows` are in the order of the result. A member that is absent from `values` stands for no value, which is neither `null` nor 0.
- `sourceRows` are positions in the input, **counted from 0**. The fifth row is 4. They name the rows of the group, also one whose quantity is missing. An estimate names only the rows it used, and an empty bin has none.
- `expected.columns` are in the order of the result. `unit`, `isAdditive` and `isRounded` are given where the example is about them.
- `filteredRows` and `rowsWithoutValue` count what was left out. Where they are absent, nothing was.
- `expectedError` has the `code`, `path` and `row` of the `PivotError`. There is no partial result.

## Comparing

Hand the text of the file to your JSON parser as it is. A parser that turns numbers into `Double` loses the last digit of 12.10 and half of the digits of 25/3 before anything is computed.

- **Exact steps** have no tolerance. The expected number is the result, to the last digit.
- **Estimates** are computed with `Double`. `tolerance` gives the largest relative difference per column, 10⁻¹¹ for the density.
- **Your own rounding** comes after the comparison. The digits of a result are part of the definition: 34 by default, 12 for estimates, or fewer with `digits`. How many a client shows, such as 8.33, is up to the client and isn't an expected value here. Fifteen digits are what survives the way through a `Double`, so a client that hands its numbers on as `Double` compares with `mean-by-region-in-15-digits`.

SQLite knows rows by their key. In a table filled in this order, key 1 is row 0. It keeps the value 12.1, not the way it was written.

## Where the numbers come from

They are worked out from the `derivation`, not copied from the output. `python3 Scripts/check-calculations.py` does it again with fractions and the formula of the density, without Swift and without reading the definitions. The tests then hold `PivotPipeline` and, for the exact steps, `PivotSQLite` against the same file.

Estimates by the rules of Silverman and Scott, weights and the other methods are compared with SciPy, NumPy, statsmodels and scikit-learn in [Tests/PivotStatisticsTests/Reference.swift](../Tests/PivotStatisticsTests/Reference.swift).

An example is only added for something the others don't show. What needs a diagram to make sense belongs elsewhere.
