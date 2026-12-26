#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Writes Tests/PivotStatisticsTests/Reference.swift: what SciPy, NumPy,
statsmodels and scikit-learn say.

Needs scipy, numpy, statsmodels and scikit-learn. Run it again only to add a case:

    python3 Scripts/statistics-reference.py > Tests/PivotStatisticsTests/Reference.swift
"""
import json

import numpy as np
from scipy import stats
from sklearn.metrics import roc_auc_score, roc_curve
from statsmodels.api import OLS
from statsmodels.nonparametric.smoothers_lowess import lowess

rng = np.random.default_rng(20261224)
x = np.round(rng.uniform(0, 20, 40), 2)
y = np.round(3 + 0.7 * x + rng.normal(0, 2, 40), 2)
w = rng.integers(1, 9, 40)
rows = [{"x": float(a), "y": float(b), "w": int(c)} for a, b, c in zip(x, y, w)]
n = len(x)
out = {"rows": rows}


def rule(values, factor):
    q1, q3 = np.quantile(values, [0.25, 0.75])
    return factor * min(values.std(ddof=1), (q3 - q1) / 1.34) * len(values) ** -0.2


def curve(values, width, grid, weights=None):
    weights = np.ones(len(values)) if weights is None else weights
    return [float((stats.norm.pdf((g - values) / width) * weights).sum() / (weights.sum() * width)) for g in grid]


for name, factor in [("silverman", 0.9), ("scott", 1.06)]:
    width = rule(y, factor)
    grid = np.linspace(y.min() - 3 * width, y.max() + 3 * width, 9)
    out[name] = {"bandwidth": float(width), "x": grid.tolist(), "density": curve(y, width, grid)}
grid = np.linspace(0, 20, 5)
out["weighted"] = {"density": curve(y, 1.5, grid, w), "reference": stats.norm.pdf(grid, y.mean(), y.std(ddof=1)).tolist()}

wx, wy = x.std(ddof=1) * n ** (-1 / 6), y.std(ddof=1) * n ** (-1 / 6)
gx, gy = np.linspace(x.min() - 3 * wx, x.max() + 3 * wx, 4), np.linspace(y.min() - 3 * wy, y.max() + 3 * wy, 4)
out["joint"] = [[float(a), float(b), float((stats.norm.pdf((a - x) / wx) * stats.norm.pdf((b - y) / wy)).sum() / (n * wx * wy))]
                for b in gy for a in gx]

out["mean-t"] = [float(v) for v in stats.t.interval(0.95, n - 1, y.mean(), stats.sem(y))]
out["prediction-t"] = [float(v) for v in stats.t.interval(0.8, n - 1, y.mean(), y.std(ddof=1) * np.sqrt(1 + 1 / n))]
out["wilson"] = [list(map(float, stats.binomtest(k, m).proportion_ci(0.95, "wilson"))) for k, m in [(7, 20), (0, 12), (12, 12)]]

fit = stats.linregress(x, y)
error = np.sqrt(((y - fit.intercept - fit.slope * x) ** 2).sum() / (n - 2))
places = [0.0, 10.0, 30.0]
t = stats.t.ppf(0.95, n - 2)
xx = ((x - x.mean()) ** 2).sum()
out["regression"] = {
    "slope": fit.slope, "intercept": fit.intercept, "r-squared": fit.rvalue ** 2, "residual-standard-error": float(error),
    "mean": [[p, fit.intercept + fit.slope * p, float(t * error * np.sqrt(1 / n + (p - x.mean()) ** 2 / xx))] for p in places],
    "prediction": [[p, fit.intercept + fit.slope * p, float(t * error * np.sqrt(1 + 1 / n + (p - x.mean()) ** 2 / xx))] for p in places],
}
out["pearson"] = float(stats.pearsonr(x, y)[0])
out["spearman"] = float(stats.spearmanr(np.round(x), np.round(y))[0])
levels = [0.01, 0.25, 0.5, 0.9, 0.999]
out["quantile"] = {name: np.quantile(y, levels, method=method).tolist() for name, method in
                   [("inverse-cdf-r1", "inverted_cdf"), ("weibull-r6", "weibull"), ("linear-r7", "linear")]}
out["normal"] = [[p, float(stats.norm.ppf(p))] for p in [1e-300, 1e-12, 0.001, 0.02425, 0.3, 0.5, 0.975, 0.999999]]
out["student"] = [[level, df, float(stats.t.ppf((1 + level) / 2, df))]
                  for level in [0.05, 0.5, 0.95, 0.999] for df in [1, 2, 7, 30, 1000, 100000]]

out["kendall"] = float(stats.kendalltau(np.round(x), np.round(y))[0])

# Years, where powers of x lose their digits unless they are centred.
years = 2000 + x
out["polynomials"] = []
for degree in [2, 3, 5]:
    center = years.mean()
    design = lambda at: np.vander((np.asarray(at) - center) / 10, degree + 1, increasing=True)
    fit = OLS(y, design(years)).fit()
    at = [2001.0, 2010.0, 2021.0]
    frame = fit.get_prediction(design(at)).summary_frame(alpha=0.1)
    out["polynomials"].append({"degree": degree, "at": at, "r-squared": fit.rsquared, "residual-standard-error": float(np.sqrt(fit.scale)),
                               **{name: frame[name].tolist() for name in ["mean", "mean_ci_lower", "mean_ci_upper", "obs_ci_lower", "obs_ci_upper"]}})
out["powers"] = np.linalg.lstsq(np.vander(x, 4, increasing=True), y, rcond=None)[0].tolist()

at = np.linspace(x.min(), x.max(), 7)
out["loess"] = [{"span": span, "iterations": steps, "estimate": lowess(y, x, frac=span, it=steps, delta=0.0, xvals=at).tolist()}
                for span in [0.3, 0.67, 1.0] for steps in [0, 1, 3]]
out["histogram"] = {name: {"edges": edges.tolist(), "count": counts.tolist(), "density": np.histogram(y, bins=rule, density=True)[0].tolist()}
                    for name, rule in [("sturges", "sturges"), ("scott", "scott"), ("freedman-diaconis", "fd"), ("7", 7)]
                    for counts, edges in [np.histogram(y, bins=rule)]}
label, score = w > 4, np.round(y / 3)
false_rate, true_rate, thresholds = roc_curve(label, score, drop_intermediate=False)
out["roc"] = {"rows": [{"s": float(a), "l": bool(b)} for a, b in zip(score, label)], "thresholds": thresholds[1:].tolist(),
              "false": false_rate.tolist(), "true": true_rate.tolist(), "auc": float(roc_auc_score(label, score))}

print("// SPDX-License-Identifier: Apache-2.0")
print("// Written by Scripts/statistics-reference.py with SciPy, NumPy, statsmodels and scikit-learn. Don't edit.")
print("\nlet referenceText = #\"\"\"")
body = json.dumps(out, indent=1)
print(body)
print("\"\"\"#")
