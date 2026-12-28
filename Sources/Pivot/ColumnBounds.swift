// SPDX-License-Identifier: Apache-2.0
import JSON

/// The nearest value that a typed column can hold, for comparing it with any number.
extension JSONNumber {
    /// The largest multiple of `10^-scale` that isn't above the number, as a count
    /// of them, and whether it is the number. Nil if there are too many.
    package func floored(toDecimals scale: Int) -> (units: Int128, isExact: Bool)? {
        guard let number = ExactDecimal(self) else { return nil }
        let scaled = number * ExactDecimal(1, exponent: scale), floor = scaled.floored
        return floor.int128.map { ($0, !(floor < scaled)) }
    }

    /// The largest value whose shortest decimal isn't above the number, and whether
    /// that is the number. Nil if the number is beyond the range.
    package func floored<Value: BinaryFloatingPoint & CustomStringConvertible>(to _: Value.Type) -> (value: Value, isExact: Bool)? {
        func decimal(_ value: Value) -> ExactDecimal? { (try? JSONNumber(parsing: value.description)).flatMap { ExactDecimal($0) } }
        guard let number = ExactDecimal(self), let double = try? doubleValue(policy: .rounded) else { return nil }
        // Rounded twice for a `Float`, so the value can be off by one step.
        var value = Value(double)
        guard value.isFinite else { return nil }
        while let shown = decimal(value), number < shown { value = value.nextDown }
        while let next = decimal(value.nextUp), !(number < next) { value = value.nextUp }
        return decimal(value).map { (value, !($0 < number)) }
    }
}
