// SPDX-License-Identifier: Apache-2.0
import Foundation
import Pivot

/// Weighted or plain values with what the estimates need from them.
struct Sample {
    var values: [Double]
    var weights: [Double]?

    var total: Double { weights?.reduce(0, +) ?? Double(values.count) }

    var mean: Double {
        // The second pass removes the rounding of the first.
        let first = weighted { $0 } / total
        return first + weighted { $0 - first } / total
    }

    /// Divided by `n - 1`; with weights by the total weight, as their number says nothing about a sample.
    var standardDeviation: Double {
        let mean = mean
        let squares = weighted { ($0 - mean) * ($0 - mean) }
        return (squares / (weights == nil ? total - 1 : total)).squareRoot()
    }

    /// How many equally weighted values would say as much.
    var effectiveCount: Double {
        guard let weights else { return Double(values.count) }
        return total * total / weights.reduce(0) { $0 + $1 * $1 }
    }

    private func weighted(_ value: (Double) -> Double) -> Double {
        guard let weights else { return values.reduce(0) { $0 + value($1) } }
        return zip(values, weights).reduce(0) { $0 + value($1.0) * $1.1 }
    }
}

/// The quantile of values in ascending order.
func quantile(_ sorted: [Double], _ probability: Double, _ method: PivotDefinition.QuantileMethod) -> Double {
    let count = Double(sorted.count)
    let position: Double = switch method { // from 0
    case .linear: (count - 1) * probability
    case .weibull: (count + 1) * probability - 1
    // A product a hair above a whole number is that number.
    case .inverseCDF: (count * probability * (1 - 4 * Double.ulpOfOne)).rounded(.up) - 1
    }
    let place = min(max(position, 0), count - 1)
    let below = Int(place.rounded(.down))
    guard below + 1 < sorted.count else { return sorted[below] }
    return sorted[below] + (place - Double(below)) * (sorted[below + 1] - sorted[below])
}

func pearson(_ x: [Double], _ y: [Double]) -> Double? {
    guard x.count > 1, Set(x).count > 1, Set(y).count > 1 else { return nil }
    let (a, b) = (Sample(values: x).mean, Sample(values: y).mean)
    var (xx, yy, xy) = (0.0, 0.0, 0.0)
    for (p, q) in zip(x, y) {
        xx += (p - a) * (p - a)
        yy += (q - b) * (q - b)
        xy += (p - a) * (q - b)
    }
    let coefficient = xy / (xx.squareRoot() * yy.squareRoot())
    return coefficient.isFinite ? min(1, max(-1, coefficient)) : nil
}

/// Ranks from 1. Equal values share the mean of theirs.
func ranks(_ values: [Double]) -> [Double] {
    let order = values.indices.sorted { values[$0] < values[$1] }
    var ranks = [Double](repeating: 0, count: values.count)
    var start = 0
    while start < order.count {
        var end = start
        while end + 1 < order.count, values[order[end + 1]] == values[order[start]] { end += 1 }
        for place in start...end { ranks[order[place]] = Double(start + end) / 2 + 1 }
        start = end + 1
    }
    return ranks
}
