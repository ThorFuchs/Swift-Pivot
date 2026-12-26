#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Derives the expected results in Examples/calculations.json a second time,
with fractions and the formula of the density and without Swift-Pivot.

    python3 Scripts/check-calculations.py

Needs nothing but Python. Each function below spells out one calculation. It
doesn't read the definition, so that a mistake there can't repeat itself here.
"""
import json
import math
import os
import sys
from decimal import ROUND_HALF_EVEN, Context, Decimal
from fractions import Fraction

path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Examples", "calculations.json")
with open(path, encoding="utf-8") as file:
    document = json.load(file, parse_float=Decimal, parse_int=Decimal)
sales, changes, invalid = (document["inputs"][name]["rows"] for name in ["sales", "changes", "invalid"])


def groups(rows, *names):
    """The rows' positions per combination, in the order of their first row."""
    found = {}
    for position, row in enumerate(rows):
        found.setdefault(tuple(row[name] for name in names), []).append(position)
    return found.items()


def rounded(value, digits):
    return Context(prec=digits, rounding=ROUND_HALF_EVEN).divide(Decimal(value.numerator), Decimal(value.denominator))


def sums():
    return [({"region": region, "channel": channel, "revenue-sum": sum(sales[i]["revenue"] for i in rows)}, rows)
            for (region, channel), rows in groups(sales, "region", "channel")]


def means(digits):
    return [({"region": region, "revenue-mean": rounded(sum(Fraction(sales[i]["revenue"]) for i in rows) / len(rows), digits)}, rows)
            for (region,), rows in groups(sales, "region")]


def quantities():
    results = []
    for (region, channel), rows in groups(sales, "region", "channel"):
        values = [sales[i]["quantity"] for i in rows if sales[i]["quantity"] is not None]
        results.append(({"region": region, "channel": channel, "rows": len(rows), "quantities": len(values),
                         "quantity-min": min(values), "quantity-mean": sum(values) / len(values)}, rows))
    return results


def bins(edges, contains):
    results = []
    for lower, upper in zip(edges, edges[1:]):
        rows = [i for i, row in enumerate(changes) if row["change"] is not None and contains(lower, row["change"], upper)]
        results.append(({"lower": lower, "upper": upper, "count": len(rows)}, rows))
    return results


def density():
    rows = [i for i, row in enumerate(sales) if row["quantity"] is not None]
    values = [float(sales[i]["quantity"]) for i in rows]
    return [({"x": x, "density": math.fsum(math.exp(-(x - v) ** 2 / 2) for v in values) / (len(values) * math.sqrt(2 * math.pi))}, rows)
            for x in range(7)]


def first_text(rows, name):
    return next(i for i, row in enumerate(rows) if isinstance(row[name], str))


derived = {
    "sum-by-region-and-channel": sums(),
    "sum-of-everything": [({"revenue-sum": sum(row["revenue"] for row in sales)}, list(range(6)))],
    "mean-by-region": means(34),
    "mean-by-region-in-15-digits": means(15),
    "rows-as-written": [({name: row[name] for name in ["revenue", "quantity"]}, [i]) for i, row in enumerate(sales)],
    "missing-quantity": quantities(),
    "only-a-missing-quantity": [({"rows": 1}, [i]) for i, row in enumerate(sales) if row["revenue"] == 2],
    "bins-of-a-width": bins(range(-10, 16, 5), lambda low, x, high: low <= x < high),
    "bins-between-edges-closed-below": bins(range(-10, 11, 5), lambda low, x, high: low <= x < high or x == high == 10),
    "bins-between-edges-closed-above": bins(range(-10, 11, 5), lambda low, x, high: low < x <= high or x == low == -10),
    "density-of-quantities": density(),
    "sum-of-an-invalid-number": first_text(invalid, "revenue"),
    "density-of-an-invalid-number": first_text(invalid, "revenue"),
}
# Rows of the input that no group of the result has.
left_out = {"only-a-missing-quantity": ("filteredRows", 5), "density-of-quantities": ("rowsWithoutValue", 1),
            **{name: ("filteredRows", 1) for name in derived if name.startswith("bins-")}}


def agree(value, expected, tolerance):
    if tolerance is None or value is None or expected is None:
        return value == expected
    return abs(float(value) - float(expected)) <= float(tolerance) * abs(float(expected))


mistakes = []
examples = {example["name"]: example for example in document["examples"]}
if len(examples) != len(document["examples"]) or examples.keys() != derived.keys():
    mistakes.append(f"not the same examples: {sorted(examples.keys() ^ derived.keys())}")
for name in examples.keys() & derived.keys():
    example, result = examples[name], derived[name]
    if "expectedError" in example:
        if example["expectedError"]["row"] != result:
            mistakes.append(f"{name}: the row is {result}")
        continue
    expected, tolerance = example["expected"], example.get("tolerance", {})
    if len(expected["rows"]) != len(result):
        mistakes.append(f"{name}: {len(result)} rows")
    for index, (row, (values, source)) in enumerate(zip(expected["rows"], result)):
        if row["values"].keys() != values.keys() or not all(
                agree(values[column], value, tolerance.get(column)) for column, value in row["values"].items()):
            mistakes.append(f"{name}, row {index}: {values}")
        if row["sourceRows"] != source:
            mistakes.append(f"{name}, row {index}: source rows {source}")
    for member in ["filteredRows", "rowsOutsideBins", "rowsWithoutValue"]:
        key, count = left_out.get(name, (None, 0))
        if expected.get(member, 0) != (count if key == member else 0):
            mistakes.append(f"{name}: {member}")

print("\n".join(sorted(mistakes)) or f"{len(examples)} examples agree")
sys.exit(1 if mistakes else 0)
