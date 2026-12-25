// SPDX-License-Identifier: Apache-2.0

/// Summaries of numbers that need no rounding.
extension Array where Element == ExactDecimal {
    var total: ExactDecimal { reduce(.zero, +) }

    /// The quantile of values in ascending order, of which there is at least one.
    func quantile(_ probability: ExactDecimal, _ method: PivotDefinition.QuantileMethod) -> ExactDecimal {
        Numbers.quantile(probability, method, of: count) { self[$0] }
    }

    /// The variance as a ratio, so that it is rounded only once. Nil if there are too few values.
    func variance(_ spread: PivotDefinition.Spread) -> (numerator: ExactDecimal, denominator: ExactDecimal)? {
        Numbers(self).variance(spread)
    }
}

/// Numbers to summarize, each of which can stand for several equal ones.
struct Numbers {
    private var values: [ExactDecimal]
    /// How often each value occurs; nil if every one occurs once.
    private var counts: [Int]?
    /// Where the run of each value ends in ascending order.
    private var ends: [Int] = []
    let count: Int

    init(_ values: [ExactDecimal], counts: [Int]? = nil) {
        self.values = values
        self.counts = counts
        count = counts?.reduce(0, +) ?? values.count
    }

    var isEmpty: Bool { count == 0 }

    var total: ExactDecimal {
        guard let counts else { return values.total }
        return zip(values, counts).reduce(.zero) { $0 + $1.0 * ExactDecimal($1.1) }
    }

    private var squares: ExactDecimal {
        guard let counts else { return values.reduce(.zero) { $0 + $1 * $1 } }
        return zip(values, counts).reduce(.zero) { $0 + $1.0 * $1.0 * ExactDecimal($1.1) }
    }

    func sorted() -> Numbers {
        guard let counts else { return Numbers(values.sorted(by: <)) }
        let order = values.indices.sorted { values[$0] < values[$1] }
        var sorted = Numbers(order.map { values[$0] }, counts: order.map { counts[$0] })
        var end = 0
        sorted.ends = order.map { end += counts[$0]; return end }
        return sorted
    }

    /// The value at a position of the ascending order. Only for ``sorted()``.
    private subscript(position: Int) -> ExactDecimal {
        guard counts != nil else { return values[position] }
        var low = 0, high = ends.count - 1
        while low < high {
            let middle = (low + high) / 2
            if ends[middle] > position { high = middle } else { low = middle + 1 }
        }
        return values[low]
    }

    /// The smallest value that isn't below `fence`. Only for ``sorted()``.
    func first(from fence: ExactDecimal) -> ExactDecimal? { values.first { !($0 < fence) } }
    /// The largest value that isn't above `fence`. Only for ``sorted()``.
    func last(upTo fence: ExactDecimal) -> ExactDecimal? { values.last { !(fence < $0) } }

    /// Only for ``sorted()`` with at least one value.
    func quantile(_ probability: ExactDecimal, _ method: PivotDefinition.QuantileMethod) -> ExactDecimal {
        Self.quantile(probability, method, of: count) { self[$0] }
    }

    static func quantile(_ probability: ExactDecimal, _ method: PivotDefinition.QuantileMethod, of count: Int,
                         _ value: (Int) -> ExactDecimal) -> ExactDecimal {
        let position: ExactDecimal // from 0
        switch method {
        case .linear: position = ExactDecimal(count - 1) * probability
        case .weibull: position = ExactDecimal(count + 1) * probability - ExactDecimal(1)
        case .inverseCDF:
            // The smallest position whose share of values reaches the probability.
            position = -((-(ExactDecimal(count) * probability)).floored) - ExactDecimal(1)
        }
        let below = position.floored
        guard !below.isNegative, let index = below.integer else { return value(0) }
        guard index < count - 1 else { return value(count - 1) }
        let lower = value(index)
        return lower + (position - below) * (value(index + 1) - lower)
    }

    /// The variance as a ratio, so that it is rounded only once. Nil if there are too few values.
    func variance(_ spread: PivotDefinition.Spread) -> (numerator: ExactDecimal, denominator: ExactDecimal)? {
        let divisor = spread == .sample ? count - 1 : count
        guard divisor > 0 else { return nil }
        // n Σx² − (Σx)²
        let sum = total
        return (ExactDecimal(count) * squares - sum * sum, ExactDecimal(count) * ExactDecimal(divisor))
    }
}
