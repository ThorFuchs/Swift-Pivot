// SPDX-License-Identifier: Apache-2.0
import Foundation

/// A least-squares polynomial in Forsythe's form: a sum of polynomials that
/// are orthogonal over the x values. Solving for powers of x directly would
/// lose most digits when the x values are years.
struct Polynomial {
    private var shifts: [Double] = []
    private var factors: [Double] = []
    /// The sum of squares of each orthogonal polynomial over the x values.
    private var norms: [Double] = []
    private var weights: [Double] = []

    /// Needs more different x values than `degree`.
    init(x: [Double], y: [Double], degree: Int) {
        var previous = [Double](repeating: 0, count: x.count)
        var current = [Double](repeating: 1, count: x.count)
        // Fitting what the terms before have left over keeps their rounding out.
        var rest = y
        for term in 0...degree {
            let norm = current.reduce(0) { $0 + $1 * $1 }
            let weight = (0..<2).reduce(0) { sum, _ in
                let step = zip(rest, current).reduce(0) { $0 + $1.0 * $1.1 } / norm
                for index in rest.indices { rest[index] -= step * current[index] }
                return sum + step
            }
            norms.append(norm)
            weights.append(weight)
            guard term < degree else { break }
            let center = zip(x, current).reduce(0) { $0 + $1.0 * $1.1 * $1.1 } / norm
            let shift = center + zip(x, current).reduce(0) { $0 + ($1.0 - center) * $1.1 * $1.1 } / norm
            let factor = term == 0 ? 0 : norm / norms[term - 1]
            shifts.append(shift)
            factors.append(factor)
            let next = x.indices.map { (x[$0] - shift) * current[$0] - factor * previous[$0] }
            (previous, current) = (current, next)
        }
    }

    private func terms(at place: Double) -> [Double] {
        var terms = [1.0]
        for (index, shift) in shifts.enumerated() {
            terms.append((place - shift) * terms[index] - (index == 0 ? 0 : factors[index] * terms[index - 1]))
        }
        return terms
    }

    func value(at place: Double) -> Double { zip(terms(at: place), weights).reduce(0) { $0 + $1.0 * $1.1 } }

    /// The variance of the curve at a place, in units of the error's.
    func leverage(at place: Double) -> Double { zip(terms(at: place), norms).reduce(0) { $0 + $1.0 * $1.0 / $1.1 } }

    /// The coefficients of 1, x, x² and so on.
    var powers: [Double] {
        var sum = [Double](repeating: 0, count: weights.count)
        var previous = sum, current = sum
        current[0] = 1
        for (term, weight) in weights.enumerated() {
            for power in sum.indices { sum[power] += weight * current[power] }
            guard term < shifts.count else { break }
            let next = sum.indices.map { power in
                (power > 0 ? current[power - 1] : 0) - shifts[term] * current[power] - factors[term] * previous[power]
            }
            (previous, current) = (current, next)
        }
        return sum
    }
}

/// Cleveland's robust locally weighted lines.
struct LocalLines {
    /// Ascending, with `y` in the same order.
    let x: [Double]
    private let y: [Double]
    private let neighbours: Int
    /// Less than 1 for rows far from the curve.
    private var trust: [Double]

    init(x: [Double], y: [Double], neighbours: Int, iterations: Int) throws {
        let order = x.indices.sorted { (x[$0], $0) < (x[$1], $1) }
        self.x = order.map { x[$0] }
        self.y = order.map { y[$0] }
        self.neighbours = neighbours
        trust = Array(repeating: 1, count: x.count)
        for _ in 0..<iterations {
            var rests: [Double] = []
            for (index, place) in self.x.enumerated() {
                if index & 63 == 0 { try Task.checkCancellation() }
                // Rows at the same place share their estimate.
                let estimate = index > 0 && self.x[index - 1] == place ? self.y[index - 1] - rests[index - 1] : value(at: place)
                rests.append(self.y[index] - estimate)
            }
            let scale = 6 * quantile(rests.map(abs).sorted(), 0.5, .linear)
            // Most rows lie on the curve: there is no scale to judge the others by.
            guard scale > 0 else { break }
            trust = rests.map { rest in
                let distance = min(abs(rest) / scale, 1)
                return (1 - distance * distance) * (1 - distance * distance)
            }
        }
    }

    func value(at place: Double) -> Double {
        // The window of `neighbours` rows whose farther end is nearest.
        var (low, high) = (0, x.count - neighbours)
        while low < high {
            let middle = (low + high) / 2
            if place > (x[middle] + x[middle + neighbours]) / 2 { low = middle + 1 } else { high = middle }
        }
        let window = low..<(low + neighbours)
        let radius = max(place - x[window.lowerBound], x[window.upperBound - 1] - place)
        func weights(trusting: Bool) -> [Double] {
            window.map { index in
                let distance = radius > 0 ? abs(x[index] - place) / radius : 0
                let near = 1 - distance * distance * distance
                return near * near * near * (trusting ? trust[index] : 1)
            }
        }
        var weights = weights(trusting: true)
        if weights.count(where: { $0 > 1e-12 }) < 2 { weights = window.map { _ in 0 } }
        var total = weights.reduce(0, +)
        if total == 0 {
            // Only outliers are near, or a single row: they are all there is to go by.
            weights = window.map { index in radius > 0 ? max(1 - abs(x[index] - place) / radius, 0) : 1 }
            total = weights.reduce(0, +)
            if total == 0 { (weights, total) = (window.map { _ in 1 }, Double(neighbours)) }
        }
        let center = zip(window, weights).reduce(0) { $0 + x[$1.0] * $1.1 } / total
        let height = zip(window, weights).reduce(0) { $0 + y[$1.0] * $1.1 } / total
        var (across, along) = (0.0, 0.0)
        for (index, weight) in zip(window, weights) {
            across += weight * (x[index] - center) * (x[index] - center)
            along += weight * (x[index] - center) * (y[index] - height)
        }
        // All weight on one place gives no slope.
        return across > 1e-14 * total * radius * radius ? height + (place - center) * along / across : height
    }
}

/// Kendall's τ-b with Knight's algorithm: it counts the swaps of a merge sort instead of all pairs.
func kendall(_ x: [Double], _ y: [Double]) -> Double? {
    let order = x.indices.sorted { (x[$0], y[$0]) < (x[$1], y[$1]) }
    /// The pairs with equal values, in a sequence where they are neighbours.
    func ties<Value: Equatable>(_ values: [Value]) -> Int {
        var (sum, run) = (0, 0)
        for index in values.indices.dropFirst() {
            run = values[index] == values[index - 1] ? run + 1 : 0
            sum += run
        }
        return sum
    }
    let pairs = x.count * (x.count - 1) / 2
    let tiedX = ties(order.map { x[$0] }), tiedBoth = ties(order.map { [x[$0], y[$0]] })
    var values = order.map { y[$0] }, swaps = 0
    var width = 1
    while width < values.count {
        var merged: [Double] = []
        merged.reserveCapacity(values.count)
        for start in stride(from: 0, to: values.count, by: 2 * width) {
            let middle = min(start + width, values.count), end = min(start + 2 * width, values.count)
            var (left, right) = (start, middle)
            while left < middle || right < end {
                if right == end || (left < middle && values[left] <= values[right]) {
                    merged.append(values[left])
                    left += 1
                } else {
                    merged.append(values[right])
                    right += 1
                    swaps += middle - left
                }
            }
        }
        values = merged
        width *= 2
    }
    let tiedY = ties(values)
    guard pairs > tiedX, pairs > tiedY else { return nil }
    let agreement = Double(pairs - tiedX - tiedY + tiedBoth - 2 * swaps)
    return min(1, max(-1, agreement / Double(pairs - tiedX).squareRoot() / Double(pairs - tiedY).squareRoot()))
}
