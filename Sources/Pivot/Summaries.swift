// SPDX-License-Identifier: Apache-2.0

/// Summaries of numbers that need no rounding.
extension Array where Element == ExactDecimal {
    var total: ExactDecimal { reduce(.zero, +) }

    /// The quantile of values in ascending order, of which there is at least one.
    func quantile(_ probability: ExactDecimal, _ method: PivotDefinition.QuantileMethod) -> ExactDecimal {
        let position: ExactDecimal // from 0
        switch method {
        case .linear: position = ExactDecimal(count - 1) * probability
        case .weibull: position = ExactDecimal(count + 1) * probability - ExactDecimal(1)
        case .inverseCDF:
            // The smallest position whose share of values reaches the probability.
            position = -((-(ExactDecimal(count) * probability)).floored) - ExactDecimal(1)
        }
        let below = position.floored
        guard !below.isNegative, let index = below.integer else { return self[0] }
        guard index < count - 1 else { return self[count - 1] }
        return self[index] + (position - below) * (self[index + 1] - self[index])
    }

    /// The variance as a ratio, so that it is rounded only once. Nil if there are too few values.
    func variance(_ spread: PivotDefinition.Spread) -> (numerator: ExactDecimal, denominator: ExactDecimal)? {
        let divisor = spread == .sample ? count - 1 : count
        guard divisor > 0 else { return nil }
        // n Σx² − (Σx)²
        let sum = total
        let squares = reduce(ExactDecimal.zero) { $0 + $1 * $1 }
        return (ExactDecimal(count) * squares - sum * sum, ExactDecimal(count) * ExactDecimal(divisor))
    }
}
