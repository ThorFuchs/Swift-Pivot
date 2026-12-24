// SPDX-License-Identifier: Apache-2.0
import JSON

/// A signed decimal of any length: `±magnitude × 10^exponent`.
///
/// Swift-JSON keeps numbers exact but has no public arithmetic on them. This
/// type adds the few operations an evaluation needs. Only `divided` rounds.
struct ExactDecimal: Sendable {
    /// Digits and exponents beyond this are refused, so that a value such as
    /// `1e999999` can't expand to a million digits.
    static let maximumDigits = 5_000

    var isNegative: Bool
    /// Base 10^9, least significant limb first, no leading zero limbs. Empty is zero.
    var limbs: [UInt32]
    var exponent: Int

    static let zero = ExactDecimal(isNegative: false, limbs: [], exponent: 0)
    static let half = ExactDecimal(5, exponent: -1)

    init(isNegative: Bool, limbs: [UInt32], exponent: Int) {
        self.isNegative = isNegative && !limbs.isEmpty
        self.limbs = limbs
        self.exponent = limbs.isEmpty ? 0 : exponent
    }

    /// `integer × 10^exponent`
    init(_ integer: Int, exponent: Int = 0) {
        var rest = integer.magnitude
        var limbs: [UInt32] = []
        while rest > 0 {
            limbs.append(UInt32(rest % 1_000_000_000))
            rest /= 1_000_000_000
        }
        self.init(isNegative: integer < 0, limbs: limbs, exponent: exponent)
    }

    /// Returns nil when the number is longer than ``maximumDigits``.
    init?(_ number: JSONNumber) {
        guard let text = try? number.numericText(style: .normalized) else { return nil }
        var digits: [UInt8] = []
        var negative = false
        var fraction = 0
        var seenPoint = false
        var exponent = 0
        var bytes = text.utf8.makeIterator()
        while let byte = bytes.next() {
            switch byte {
            case UInt8(ascii: "-"): negative = true
            case UInt8(ascii: "."): seenPoint = true
            case UInt8(ascii: "e"), UInt8(ascii: "E"):
                var rest = ""
                while let next = bytes.next() { rest.unicodeScalars.append(Unicode.Scalar(next)) }
                guard let value = Int(rest) else { return nil }
                exponent = value
            default:
                digits.append(byte - UInt8(ascii: "0"))
                if seenPoint { fraction += 1 }
            }
        }
        exponent -= fraction
        guard digits.count <= Self.maximumDigits, abs(exponent) <= Self.maximumDigits else { return nil }
        self.init(isNegative: negative, limbs: Self.limbs(digits: digits), exponent: exponent)
    }

    // MARK: Output

    var json: JSON {
        guard !limbs.isEmpty else { return .number(JSONNumber(integer: 0)) }
        var digits = Self.digits(limbs)
        var exponent = exponent
        while digits.count > 1, digits.last == 0 {
            digits.removeLast()
            exponent += 1
        }
        var text = isNegative ? "-" : ""
        let body = String(decoding: digits.map { $0 + UInt8(ascii: "0") }, as: UTF8.self)
        let integerDigits = digits.count + exponent
        if exponent >= 0, integerDigits <= 21 {
            text += body + String(repeating: "0", count: exponent)
        } else if exponent < 0, integerDigits > 0 {
            text += body.prefix(integerDigits) + "." + body.dropFirst(integerDigits)
        } else if exponent < 0, integerDigits > -6 {
            text += "0." + String(repeating: "0", count: -integerDigits) + body
        } else {
            text += body + "e" + String(exponent)
        }
        // The text is a JSON number by construction and within the parser's limits.
        guard let number = try? JSONNumber(parsing: text) else { preconditionFailure("not a number: \(text)") }
        return .number(number)
    }

    var isZero: Bool { limbs.isEmpty }

    /// The integer value, if it is one and fits.
    var integer: Int? {
        if limbs.isEmpty { return 0 }
        guard exponent >= 0, exponent < 19 else { return nil }
        var value = 0
        for limb in Self.scaled(limbs, by: exponent).reversed() {
            let (product, overflow) = value.multipliedReportingOverflow(by: 1_000_000_000)
            let (sum, carry) = product.addingReportingOverflow(Int(limb))
            guard !overflow, !carry else { return nil }
            value = sum
        }
        return isNegative ? -value : value
    }

    // MARK: Arithmetic

    static prefix func - (value: Self) -> Self {
        Self(isNegative: !value.isNegative, limbs: value.limbs, exponent: value.exponent)
    }

    static func + (a: Self, b: Self) -> Self {
        if a.isZero { return b }
        if b.isZero { return a }
        let exponent = min(a.exponent, b.exponent)
        let x = scaled(a.limbs, by: a.exponent - exponent)
        let y = scaled(b.limbs, by: b.exponent - exponent)
        if a.isNegative == b.isNegative {
            return Self(isNegative: a.isNegative, limbs: sum(x, y), exponent: exponent)
        }
        return isLess(x, y)
            ? Self(isNegative: b.isNegative, limbs: difference(y, x), exponent: exponent)
            : Self(isNegative: a.isNegative, limbs: difference(x, y), exponent: exponent)
    }

    static func - (a: Self, b: Self) -> Self { a + (-b) }

    static func * (a: Self, b: Self) -> Self {
        Self(isNegative: a.isNegative != b.isNegative, limbs: product(a.limbs, b.limbs), exponent: a.exponent + b.exponent)
    }

    static func < (a: Self, b: Self) -> Bool {
        guard a.exponent == b.exponent, a.isNegative == b.isNegative else { return (a - b).isNegative }
        return a.isNegative ? isLess(b.limbs, a.limbs) : isLess(a.limbs, b.limbs)
    }

    /// The quotient, exact where the division terminates within `digits`
    /// significant digits, otherwise rounded half to even.
    func divided(by divisor: Self, digits: Int) -> (value: Self, isRounded: Bool) {
        precondition(!divisor.isZero, "division by zero")
        guard !isZero else { return (.zero, false) }
        let shift = max(0, digits + Self.digits(divisor.limbs).count - Self.digits(limbs).count + 1)
        let (quotient, remainder) = Self.division(Self.scaled(limbs, by: shift), divisor.limbs)
        let negative = isNegative != divisor.isNegative
        let exponent = exponent - divisor.exponent - shift
        if remainder.isEmpty { return (Self(isNegative: negative, limbs: quotient, exponent: exponent), false) }

        return (Self.rounded(negative, quotient, exponent, digits: digits, hasRest: true), true)
    }

    /// The square root of `self / divisor`, neither of them negative, rounded
    /// once like ``divided(by:digits:)``.
    func squareRoot(over divisor: Self, digits: Int) -> (value: Self, isRounded: Bool) {
        precondition(!divisor.isZero && !divisor.isNegative && !isNegative, "a root needs a ratio that isn't negative")
        guard !isZero else { return (.zero, false) }
        // Enough digits for the root, and an even exponent that can be halved.
        var shift = max(0, 2 * digits + 2 + Self.digits(divisor.limbs).count - Self.digits(limbs).count + 1)
        if (exponent - divisor.exponent - shift) % 2 != 0 { shift += 1 }
        let (square, remainder) = Self.division(Self.scaled(limbs, by: shift), divisor.limbs)
        let root = Self.integerSquareRoot(square)
        let halved = (exponent - divisor.exponent - shift) / 2
        let isExact = remainder.isEmpty && Self.product(root, root) == square
        let value = Self(isNegative: false, limbs: root, exponent: halved)
        if isExact, Self.significantDigits(root) <= digits { return (value, false) }
        return (Self.rounded(false, root, halved, digits: digits, hasRest: !isExact), true)
    }

    /// Rounds half to even. `hasRest` says that something lies beyond the given digits.
    private static func rounded(_ negative: Bool, _ limbs: [UInt32], _ exponent: Int, digits: Int, hasRest: Bool) -> Self {
        let excess = Self.digits(limbs).count - digits
        guard excess > 0 else { preconditionFailure("the shift leaves at least one digit to round") }
        var (kept, rest) = division(limbs, scaled([1], by: excess))
        let half = scaled([5], by: excess - 1)
        if isLess(half, rest) || (half == rest && (hasRest || (kept.first ?? 0) % 2 == 1)) { kept = sum(kept, [1]) }
        return Self(isNegative: negative, limbs: kept, exponent: exponent + excess)
    }

    /// The largest integer not above `self / divisor`, for a positive divisor.
    func flooredQuotient(by divisor: Self) -> Self {
        let common = min(exponent, divisor.exponent)
        let (quotient, remainder) = Self.division(
            Self.scaled(limbs, by: exponent - common), Self.scaled(divisor.limbs, by: divisor.exponent - common))
        let value = Self(isNegative: isNegative, limbs: quotient, exponent: 0)
        return isNegative && !remainder.isEmpty ? value - Self(1) : value
    }

    /// Rounds half to even to this many significant digits.
    func rounded(digits: Int) -> Self {
        Self.significantDigits(limbs) <= digits ? self : Self.rounded(isNegative, limbs, exponent, digits: digits, hasRest: false)
    }

    /// The largest integer not above the value.
    var floored: Self { flooredQuotient(by: Self(1)) }

    // MARK: Magnitudes

    private static let base: UInt64 = 1_000_000_000

    private static func trimmed(_ limbs: [UInt32]) -> [UInt32] {
        var limbs = limbs
        while limbs.last == 0 { limbs.removeLast() }
        return limbs
    }

    private static func limbs(digits: [UInt8]) -> [UInt32] {
        var limbs: [UInt32] = []
        var end = digits.count
        while end > 0 {
            let start = max(0, end - 9)
            limbs.append(digits[start..<end].reduce(0) { $0 * 10 + UInt32($1) })
            end = start
        }
        return trimmed(limbs)
    }

    private static func digits(_ limbs: [UInt32]) -> [UInt8] {
        var digits: [UInt8] = []
        for limb in limbs {
            var rest = limb
            for _ in 0..<9 {
                digits.append(UInt8(rest % 10))
                rest /= 10
            }
        }
        while digits.last == 0 { digits.removeLast() }
        return digits.reversed()
    }

    private static func scaled(_ limbs: [UInt32], by power: Int) -> [UInt32] {
        guard power > 0, !limbs.isEmpty else { return limbs }
        var factor: UInt64 = 1
        for _ in 0..<(power % 9) { factor *= 10 }
        return Array(repeating: 0, count: power / 9) + (factor == 1 ? limbs : product(limbs, [UInt32(factor)]))
    }

    private static func isLess(_ a: [UInt32], _ b: [UInt32]) -> Bool {
        if a.count != b.count { return a.count < b.count }
        for index in a.indices.reversed() where a[index] != b[index] { return a[index] < b[index] }
        return false
    }

    private static func sum(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        var result: [UInt32] = []
        result.reserveCapacity(max(a.count, b.count) + 1)
        var carry: UInt64 = 0
        for index in 0..<max(a.count, b.count) {
            let total = carry + UInt64(index < a.count ? a[index] : 0) + UInt64(index < b.count ? b[index] : 0)
            result.append(UInt32(total % base))
            carry = total / base
        }
        if carry > 0 { result.append(UInt32(carry)) }
        return result
    }

    /// `a - b` for `a >= b`.
    private static func difference(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        var result: [UInt32] = []
        result.reserveCapacity(a.count)
        var borrow: UInt64 = 0
        for index in a.indices {
            let taken = borrow + UInt64(index < b.count ? b[index] : 0)
            let value = UInt64(a[index])
            borrow = value < taken ? 1 : 0
            result.append(UInt32(value + borrow * base - taken))
        }
        return trimmed(result)
    }

    private static func product(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        guard !a.isEmpty, !b.isEmpty else { return [] }
        var result = [UInt64](repeating: 0, count: a.count + b.count)
        for i in a.indices {
            var carry: UInt64 = 0
            for j in b.indices {
                let total = result[i + j] + UInt64(a[i]) * UInt64(b[j]) + carry
                result[i + j] = total % base
                carry = total / base
            }
            result[i + b.count] += carry
        }
        return trimmed(result.map { UInt32($0) })
    }

    /// Long division, limb by limb (Knuth's algorithm D).
    static func division(_ a: [UInt32], _ b: [UInt32]) -> (quotient: [UInt32], remainder: [UInt32]) {
        if isLess(a, b) { return ([], a) }
        if b.count == 1 {
            var quotient = a, rest: UInt64 = 0
            for index in a.indices.reversed() {
                let value = rest * base + UInt64(a[index])
                quotient[index] = UInt32(value / UInt64(b[0]))
                rest = value % UInt64(b[0])
            }
            return (trimmed(quotient), rest == 0 ? [] : [UInt32(rest)])
        }
        // Scaled so that the divisor's first limb is at least half the base,
        // the guess from two limbs is at most two too large.
        let scale = UInt32(base / (UInt64(b[b.count - 1]) + 1))
        let divisor = product(b, [scale])
        let count = divisor.count
        var rest = product(a, [scale])
        rest += Array(repeating: 0, count: a.count + 1 - rest.count)
        let first = UInt64(divisor[count - 1]), second = UInt64(divisor[count - 2])
        var quotient = [UInt32](repeating: 0, count: rest.count - count)
        for index in quotient.indices.reversed() {
            let leading = UInt64(rest[index + count]) * base + UInt64(rest[index + count - 1])
            var guess = leading / first, left = leading % first
            while guess >= base || guess * second > left * base + UInt64(rest[index + count - 2]) {
                guess -= 1
                left += first
                if left >= base { break }
            }
            var borrow: Int64 = 0, carry: UInt64 = 0
            for place in 0..<count {
                let taken = guess * UInt64(divisor[place]) + carry
                carry = taken / base
                let value = Int64(rest[index + place]) - Int64(taken % base) - borrow
                borrow = value < 0 ? 1 : 0
                rest[index + place] = UInt32(value + borrow * Int64(base))
            }
            let value = Int64(rest[index + count]) - Int64(carry) - borrow
            rest[index + count] = 0
            if value < 0 {
                // The guess was still one too large: add the divisor back.
                guess -= 1
                var carry: UInt64 = 0
                for place in 0..<count {
                    let total = UInt64(rest[index + place]) + UInt64(divisor[place]) + carry
                    rest[index + place] = UInt32(total % base)
                    carry = total / base
                }
            }
            quotient[index] = UInt32(guess)
        }
        return (trimmed(quotient), division(trimmed(rest), [scale]).quotient)
    }

    private static func significantDigits(_ limbs: [UInt32]) -> Int {
        let digits = digits(limbs)
        return digits.count - (digits.reversed().firstIndex { $0 != 0 } ?? 0)
    }

    /// The largest integer whose square isn't above `value`, by Newton's method.
    private static func integerSquareRoot(_ value: [UInt32]) -> [UInt32] {
        guard !value.isEmpty else { return [] }
        // Any start not below the root converges from above; this one is close.
        let digits = digits(value)
        let lead = digits.count <= 16 ? digits.count : 16 - digits.count % 2
        let leading = digits.prefix(lead).reduce(0) { $0 * 10 + UInt64($1) }
        let start = UInt64((Double(leading).squareRoot() * 1.000001).rounded(.up)) + 1
        var root = scaled(Self(Int(start)).limbs, by: (digits.count - lead) / 2)
        while true {
            let next = division(sum(root, division(value, root).quotient), [2]).quotient
            guard isLess(next, root) else { return root }
            root = next
        }
    }
}

extension JSON {
    /// A computed floating-point number without the last digits, which differ between platforms.
    package static func number(_ value: Double, digits: Int) throws -> JSON {
        guard let exact = try ExactDecimal(JSONNumber.fromFiniteDouble(value)) else { preconditionFailure("a Double has few digits") }
        return exact.rounded(digits: digits).json
    }
}
