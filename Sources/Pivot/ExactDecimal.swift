// SPDX-License-Identifier: Apache-2.0
import JSON

/// A signed decimal of any length: `±magnitude × 10^exponent`.
///
/// Swift-JSON keeps numbers exact but has no public arithmetic on them. This
/// type adds the few operations an evaluation needs. Only `divided`, `rounded`
/// and `squareRoot` round.
///
/// Nearly every number fits into an `Int128`, and then so does the arithmetic.
/// What doesn't goes on in limbs of nine digits, without any other difference.
struct ExactDecimal: Sendable {
    /// Swift-JSON reads and writes numbers of up to this many digits.
    /// Longer ones and larger exponents are refused, so that a value such as
    /// `1e999999` can't expand to a million digits.
    static let maximumDigits = 4_096

    private enum Coefficient {
        case small(Int128)
        /// Base 10^9, least significant limb first, no leading zero limbs, never empty.
        case large(isNegative: Bool, [UInt32])
    }

    private let coefficient: Coefficient
    let exponent: Int

    static let zero = ExactDecimal(0)
    static let one = ExactDecimal(1)
    static let half = ExactDecimal(5, exponent: -1)

    /// `coefficient × 10^exponent`
    init(_ coefficient: some FixedWidthInteger & SignedInteger, exponent: Int = 0) {
        self.coefficient = .small(Int128(coefficient))
        self.exponent = coefficient == 0 ? 0 : exponent
    }

    init(isNegative: Bool, limbs: [UInt32], exponent: Int) {
        self.exponent = limbs.isEmpty ? 0 : exponent
        // Four limbs are 36 digits, an Int128 holds every number of 38.
        guard limbs.count <= 4 else {
            coefficient = .large(isNegative: isNegative, limbs)
            return
        }
        let magnitude = limbs.reversed().reduce(Int128(0)) { $0 * Int128(Self.base) + Int128($1) }
        coefficient = .small(isNegative ? -magnitude : magnitude)
    }

    /// Returns nil when the number is longer than ``maximumDigits``.
    init?(_ number: JSONNumber) {
        if number.isInteger, let integer = try? number.integer(as: Int128.self) {
            self.init(integer)
            return
        }
        guard let text = try? number.numericText(style: .normalized) else { return nil }
        var digits: [UInt8] = []
        var value: Int128 = 0
        var count = 0, fraction = 0, exponent = 0
        var isNegative = false, seenPoint = false
        var bytes = text.utf8.makeIterator()
        while let byte = bytes.next() {
            switch byte {
            case UInt8(ascii: "-"): isNegative = true
            case UInt8(ascii: "."): seenPoint = true
            case UInt8(ascii: "e"), UInt8(ascii: "E"):
                var rest = ""
                while let next = bytes.next() { rest.unicodeScalars.append(Unicode.Scalar(next)) }
                guard let value = Int(rest) else { return nil }
                exponent = value
            default:
                let digit = byte - UInt8(ascii: "0")
                count += 1
                if seenPoint { fraction += 1 }
                if count <= 38 {
                    value = value * 10 + Int128(digit)
                } else {
                    if count == 39 { digits = String(value).utf8.map { $0 - UInt8(ascii: "0") } }
                    digits.append(digit)
                }
            }
        }
        exponent -= fraction
        guard count <= Self.maximumDigits, abs(exponent) <= 2 * Self.maximumDigits else { return nil }
        if count <= 38 {
            self.init(isNegative ? -value : value, exponent: exponent)
        } else {
            self.init(isNegative: isNegative, limbs: Self.limbs(digits: digits), exponent: exponent)
        }
    }

    // MARK: Output

    /// The value as a number of a table. Throws if it has become longer than Swift-JSON can read.
    func json(at path: String, row: Int? = nil) throws -> JSON {
        if case .small(let value) = coefficient, exponent == 0 { return .number(JSONNumber(integer: value)) }
        var digits = digits
        guard !digits.isEmpty else { return .number(JSONNumber(integer: 0)) }
        let isInteger = exponent == 0
        var exponent = exponent
        while !isInteger, digits.count > 1, digits.last == 0 {
            digits.removeLast()
            exponent += 1
        }
        var text = isNegative ? "-" : ""
        let body = String(decoding: digits.map { $0 + UInt8(ascii: "0") }, as: UTF8.self)
        let integerDigits = digits.count + exponent
        if exponent == 0 || (exponent > 0 && integerDigits <= Self.plainDigits) {
            text += body + String(repeating: "0", count: exponent)
        } else if exponent < 0, integerDigits > 0 {
            text += body.prefix(integerDigits) + "." + body.dropFirst(integerDigits)
        } else if exponent < 0, integerDigits > -6 {
            text += "0." + String(repeating: "0", count: -integerDigits) + body
        } else {
            text += body + "e" + String(exponent)
        }
        guard digits.count <= Self.maximumDigits, abs(exponent) <= 2 * Self.maximumDigits,
              let number = try? JSONNumber(parsing: text) else {
            throw PivotError(.limitExceeded, at: path, row: row, "The computed number has more than \(Self.maximumDigits) digits.")
        }
        return .number(number)
    }

    /// Integers up to this length are written without an exponent. An `Int128` has at most 39 digits.
    private static let plainDigits = 39

    var isNegative: Bool {
        switch coefficient {
        case .small(let value): value < 0
        case .large(let isNegative, _): isNegative
        }
    }

    /// Whether an integer is even. One with zeros at its end is.
    var isEven: Bool {
        if exponent > 0 { return true }
        return switch coefficient {
        case .small(let value): value % 2 == 0
        case .large(_, let limbs): limbs[0] % 2 == 0
        }
    }

    /// The magnitude in limbs, for the operations that go beyond an `Int128`.
    var limbs: [UInt32] {
        switch coefficient {
        case .large(_, let limbs): return limbs
        case .small(let value):
            var limbs: [UInt32] = []
            func append(_ part: UInt64) { limbs += [UInt32(part % Self.base), UInt32(part / Self.base)] }
            // At most three parts of 18 digits, so that a single 128-bit division is needed per part.
            var rest = value.magnitude
            while rest > UInt128(UInt64.max) {
                let (quotient, part) = rest.quotientAndRemainder(dividingBy: UInt128(Self.base * Self.base))
                append(UInt64(part))
                rest = quotient
            }
            var last = UInt64(rest)
            while last > 0 {
                limbs.append(UInt32(last % Self.base))
                last /= Self.base
            }
            while limbs.last == 0 { limbs.removeLast() }
            return limbs
        }
    }

    private var digits: [UInt8] {
        switch coefficient {
        case .small(0): []
        case .small(let value): String(value.magnitude).utf8.map { $0 - UInt8(ascii: "0") }
        case .large(_, let limbs): Self.digits(limbs)
        }
    }

    var isZero: Bool { if case .small(0) = coefficient { true } else { false } }

    /// The integer value, if it is one and fits.
    var integer: Int? { int128.flatMap { Int(exactly: $0) } }

    /// The integer value, if it is one and fits.
    var int128: Int128? {
        guard case .small(let value) = coefficient else { return nil }
        if exponent >= 0 { return Self.shifted(value, by: exponent) }
        // 12.0 and 1.2e1 are integers too.
        guard exponent >= -38 else { return nil }
        let (quotient, rest) = value.quotientAndRemainder(dividingBy: Self.powers[-exponent])
        return rest == 0 ? quotient : nil
    }

    // MARK: Arithmetic

    /// 10^0 to 10^38, all that fit.
    private static let powers: [Int128] = (0...38).reduce(into: []) { powers, _ in powers.append((powers.last ?? 0) * 10 + (powers.isEmpty ? 1 : 0)) }

    private static func shifted(_ value: Int128, by power: Int) -> Int128? {
        guard power > 0 else { return value }
        guard power <= 38 else { return nil }
        let (product, overflow) = value.multipliedReportingOverflow(by: powers[power])
        return overflow ? nil : product
    }

    /// Both coefficients over the same exponent, if they fit.
    private static func aligned(_ a: Self, _ b: Self) -> (a: Int128, b: Int128, exponent: Int)? {
        guard case .small(let x) = a.coefficient, case .small(let y) = b.coefficient else { return nil }
        if a.exponent == b.exponent { return (x, y, a.exponent) }
        if a.exponent > b.exponent { return shifted(x, by: a.exponent - b.exponent).map { ($0, y, b.exponent) } }
        return shifted(y, by: b.exponent - a.exponent).map { (x, $0, a.exponent) }
    }

    static prefix func - (value: Self) -> Self {
        if case .small(let small) = value.coefficient, small != .min { return Self(-small, exponent: value.exponent) }
        return Self(isNegative: !value.isNegative, limbs: value.limbs, exponent: value.exponent)
    }

    static func + (a: Self, b: Self) -> Self {
        if a.isZero { return b }
        if b.isZero { return a }
        if let (x, y, exponent) = aligned(a, b) {
            let (total, overflow) = x.addingReportingOverflow(y)
            if !overflow { return Self(total, exponent: exponent) }
        }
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
        if case .small(let x) = a.coefficient, case .small(let y) = b.coefficient {
            let (product, overflow) = x.multipliedReportingOverflow(by: y)
            if !overflow { return Self(product, exponent: a.exponent + b.exponent) }
        }
        return Self(isNegative: a.isNegative != b.isNegative, limbs: product(a.limbs, b.limbs), exponent: a.exponent + b.exponent)
    }

    static func < (a: Self, b: Self) -> Bool {
        if let (x, y, _) = aligned(a, b) { return x < y }
        return (a - b).isNegative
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
        if let (value, divisor, _) = Self.aligned(self, divisor) {
            let (quotient, rest) = value.quotientAndRemainder(dividingBy: divisor)
            return Self(rest < 0 ? quotient - 1 : quotient)
        }
        let common = min(exponent, divisor.exponent)
        let (quotient, remainder) = Self.division(
            Self.scaled(limbs, by: exponent - common), Self.scaled(divisor.limbs, by: divisor.exponent - common))
        let value = Self(isNegative: isNegative, limbs: quotient, exponent: 0)
        return isNegative && !remainder.isEmpty ? value - .one : value
    }

    /// The same, and whether that changed the value.
    func reportingRounded(digits: Int) -> (value: Self, isRounded: Bool) {
        Self.significantDigits(limbs) <= digits ? (self, false) : (rounded(digits: digits), true)
    }

    /// Rounds half to even to this many significant digits.
    func rounded(digits: Int) -> Self {
        Self.significantDigits(limbs) <= digits ? self : Self.rounded(isNegative, limbs, exponent, digits: digits, hasRest: false)
    }

    /// The largest integer not above the value.
    var floored: Self { flooredQuotient(by: .one) }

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

extension ExactDecimal: CustomStringConvertible {
    /// For messages.
    var description: String { (try? json(at: ""))?.description ?? "A number of more than \(Self.maximumDigits) digits" }
}

extension JSON {
    /// A computed floating-point number without the last digits, which differ between platforms.
    package static func number(_ value: Double, digits: Int) throws -> JSON {
        guard let exact = try ExactDecimal(JSONNumber.fromFiniteDouble(value)) else { preconditionFailure("a Double has few digits") }
        return try exact.rounded(digits: digits).json(at: "digits")
    }
}
