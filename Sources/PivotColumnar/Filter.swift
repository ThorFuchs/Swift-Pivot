// SPDX-License-Identifier: Apache-2.0
#if Columnar
import Columnar
import JSON
import Pivot

/// A piece of SQL with a value for each `?`.
struct Fragment: Sendable {
    var sql: String
    var values: [ColumnarValue] = []

    static func joined(_ parts: [Fragment], by separator: String) -> Fragment {
        Fragment(sql: parts.map(\.sql).joined(separator: separator), values: parts.flatMap(\.values))
    }
}

/// Conditions as SQL that is true or false, never `NULL`.
struct FilterCompiler {
    typealias Condition = PivotDefinition.Condition

    let table: Table

    /// `passes` holds for the rows to keep. `needsMemory` holds for a row whose
    /// test DuckDB can't judge like Pivot, usually because a text is compared
    /// with a number, which is an error; nil if there can't be any.
    struct Compiled {
        var passes: Fragment
        var needsMemory: Fragment?
    }

    /// Nil if the conditions have to be tested in memory.
    func compile(_ conditions: [Condition]) -> Compiled? {
        // DuckDB bounds the depth of an expression.
        guard Self.size(of: conditions) <= 500 else { return nil }
        return all(conditions)
    }

    private static func size(of conditions: [Condition]) -> Int {
        conditions.reduce(0) { sum, condition in
            switch condition {
            case .column: sum + 1
            case .any(let list), .all(let list): sum + 1 + size(of: list)
            case .not(let inner): sum + 1 + size(of: [inner])
            }
        }
    }

    private func compile(_ condition: Condition) -> Compiled? {
        switch condition {
        case .column(let name, let test): return table.columns[name].flatMap { compile($0, test) }
        case .not(let inner):
            guard var compiled = compile(inner) else { return nil }
            compiled.passes = negated(compiled.passes)
            return compiled
        case .all(let list): return all(list)
        case .any(let list): return chain(list, by: " OR ", untilMet: true)
        }
    }

    private func all(_ list: [Condition]) -> Compiled? { chain(list, by: " AND ", untilMet: false) }

    /// Like Pivot, a condition is only tested if the ones before it haven't decided.
    private func chain(_ list: [Condition], by separator: String, untilMet: Bool) -> Compiled? {
        var passes: [Fragment] = [], exceptions: [Fragment] = []
        for condition in list {
            guard let compiled = compile(condition) else { return nil }
            if let exception = compiled.needsMemory {
                let before = untilMet ? passes.map(negated) : passes
                exceptions.append(wrapped(.joined(before + [exception], by: " AND ")))
            }
            passes.append(compiled.passes)
        }
        return Compiled(passes: wrapped(.joined(passes, by: separator)),
                        needsMemory: exceptions.isEmpty ? nil : wrapped(.joined(exceptions, by: " OR ")))
    }

    private func wrapped(_ fragment: Fragment) -> Fragment { Fragment(sql: "(\(fragment.sql))", values: fragment.values) }
    private func negated(_ fragment: Fragment) -> Fragment { Fragment(sql: "(NOT \(fragment.sql))", values: fragment.values) }

    private func compile(_ column: Column, _ test: Condition.Test) -> Compiled? {
        switch test {
        case .isPresent: return Compiled(passes: isPresent(column))
        case .isMissing: return Compiled(passes: Fragment(sql: "(\(quoted(column.name)) IS NULL)"))
        case .isEqual(let operand): return equals(column, [operand])
        case .isNotEqual(let operand):
            guard var compiled = equals(column, [operand]) else { return nil }
            compiled.passes = negated(compiled.passes)
            return compiled
        case .isOneOf(let operands): return equals(column, operands)
        case .contains(let text, let ignoresCase): return contains(column, text, ignoresCase: ignoresCase)
        case .isLess(let operand): return compare(column, operand, .less)
        case .isAtMost(let operand): return compare(column, operand, .atMost)
        case .isGreater(let operand): return compare(column, operand, .greater)
        case .isAtLeast(let operand): return compare(column, operand, .atLeast)
        }
    }

    private func isPresent(_ column: Column) -> Fragment { Fragment(sql: "(\(quoted(column.name)) IS NOT NULL)") }

    /// No value of the column can be tested.
    private func impossible(_ column: Column) -> Compiled { Compiled(passes: Fragment(sql: "(false)"), needsMemory: isPresent(column)) }

    private func equals(_ column: Column, _ operands: [JSON]) -> Compiled? {
        if column.kind == .other { return impossible(column) }
        var bounds: [Fragment] = []
        for operand in operands {
            // `null` counts as no value, and nothing in a column equals a value of another kind.
            guard Self.isComparable(column, operand) || (column.kind == .boolean && operand.booleanValue != nil) else { continue }
            guard let bound = bound(operand, for: column) else { return nil }
            if case .value(let value) = bound { bounds.append(value) }
        }
        guard !bounds.isEmpty else { return Compiled(passes: Fragment(sql: "(false)")) }
        let list = Fragment.joined(bounds, by: ", ")
        return Compiled(passes: Fragment(sql: "(\(quoted(column.name)) IS NOT NULL AND \(column.sql) IN (\(list.sql)))", values: list.values))
    }

    private enum Comparison: String { case less = "<", atMost = "<=", greater = ">", atLeast = ">=" }

    private func compare(_ column: Column, _ operand: JSON, _ comparison: Comparison) -> Compiled? {
        guard Self.isComparable(column, operand) else { return impossible(column) }
        guard let bound = bound(operand, for: column) else { return nil }
        let isBelow = comparison == .less || comparison == .atMost
        let (value, sign, other): (String, String, Fragment) = switch bound {
        case .value(let fragment): (column.sql, comparison.rawValue, fragment)
        // Between two values that the column can hold, "less" and "at most" are the same.
        case .below(let fragment): (column.sql, isBelow ? "<=" : ">", fragment)
        case .above(let fragment): (column.sql, isBelow ? "<" : ">=", fragment)
        case .written(let fragment): (column.written(column.sql), comparison.rawValue, fragment)
        }
        // Infinity and NaN aren't JSON, and the text of a year with more or fewer than four digits doesn't sort by time.
        let exception: String? = switch column.kind {
        case .double, .float: "NOT isfinite(\(column.sql))"
        case .date: "\(column.sql) < DATE '0001-01-01' OR \(column.sql) > DATE '9999-12-31'"
        case .timestamp:
            "\(column.sql) < TIMESTAMP '0001-01-01 00:00:00' OR \(column.sql) > TIMESTAMP '9999-12-31 23:59:59.999999'"
        default: nil
        }
        return Compiled(passes: Fragment(sql: "(\(quoted(column.name)) IS NOT NULL AND \(value) \(sign) \(other.sql))", values: other.values),
                        needsMemory: exception.map { Fragment(sql: "(\(quoted(column.name)) IS NOT NULL AND (\($0)))") })
    }

    private func contains(_ column: Column, _ text: String, ignoresCase: Bool) -> Compiled {
        guard column.kind == .text || column.isTemporal else { return impossible(column) }
        let written = column.written(column.sql)
        // DuckDB's lower() replaces letter by letter, as Pivot does.
        let (whole, part) = ignoresCase ? ("lower(\(written))", text.simpleLowercase) : (written, text)
        return Compiled(passes: Fragment(sql: "(\(quoted(column.name)) IS NOT NULL AND contains(\(whole), ?))", values: [.text(part)]))
    }

    private static func isComparable(_ column: Column, _ operand: JSON) -> Bool {
        column.isNumeric ? operand.numberValue != nil : (column.kind == .text || column.isTemporal) && operand.stringValue != nil
    }

    // MARK: Operands

    /// An operand among the values that the column can hold.
    private enum Bound {
        case value(Fragment)
        /// The operand lies between this value and the next larger one.
        case below(Fragment)
        /// The operand lies between this value and the next smaller one.
        case above(Fragment)
        /// The operand has to be compared with the written values.
        case written(Fragment)
    }

    /// Nil if the operand is beyond what DuckDB compares exactly.
    private func bound(_ operand: JSON, for column: Column) -> Bound? {
        switch column.kind {
        case .boolean: return operand.booleanValue.map { .value(Fragment(sql: "\($0)")) }
        case .text: return operand.stringValue.map { .value(Fragment(sql: "?", values: [.text($0)])) }
        case .date, .timestamp: return operand.stringValue.map { Self.date($0, column.kind) }
        case .integer: return operand.numberValue.flatMap { Self.exact($0, scale: nil) }
        case .decimal(let scale): return operand.numberValue.flatMap { Self.exact($0, scale: scale) }
        case .double: return operand.numberValue?.floored(to: Double.self).map { Self.floor("CAST('\($0.value)' AS DOUBLE)", $0.isExact) }
        case .float: return operand.numberValue?.floored(to: Float.self).map { Self.floor("CAST('\($0.value)' AS FLOAT)", $0.isExact) }
        case .other: return nil
        }
    }

    private static func floor(_ sql: String, _ isExact: Bool) -> Bound { isExact ? .value(Fragment(sql: sql)) : .below(Fragment(sql: sql)) }

    /// The scale is the one of a `DECIMAL`, nil for an integer.
    private static func exact(_ number: JSONNumber, scale: Int?) -> Bound? {
        guard let (units, isExact) = number.floored(toDecimals: scale ?? 0) else { return nil }
        guard let scale else { return floor("CAST('\(units)' AS HUGEINT)", isExact) }
        // A DECIMAL has 38 digits, an Int128 can have 39.
        guard String(units.magnitude).utf8.count <= 38 else { return nil }
        return floor("CAST('\(ColumnarDecimal(unscaled: units, scale: scale))' AS DECIMAL(38, \(scale)))", isExact)
    }

    /// A date as the column writes it can be compared as a date, which is much faster than comparing texts.
    private static func date(_ text: String, _ kind: Column.Kind) -> Bound {
        let written = Bound.written(Fragment(sql: "?", values: [.text(text)]))
        let bytes = Array(text.utf8)
        guard bytes.count >= 10, let day = String(validating: bytes[..<10], as: UTF8.self), CalendarDate(day) != nil else { return written }
        guard case .timestamp(let isInstant) = kind else { return bytes.count == 10 ? .value(Fragment(sql: "DATE '\(day)'")) : written }
        // The text of midnight goes on after the day, so it is larger.
        if bytes.count == 10 { return .above(Fragment(sql: "TIMESTAMP '\(day) 00:00:00'")) }

        var time = bytes[10...]
        if isInstant {
            guard time.suffix(6).elementsEqual("+00:00".utf8) else { return written }
            time = time.dropLast(6)
        }
        guard time.first == UInt8(ascii: "T"), let clock = String(validating: time.dropFirst(), as: UTF8.self) else { return written }
        let parts = clock.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let numbers = parts[0].split(separator: ":", omittingEmptySubsequences: false)
        func isDigits(_ text: Substring) -> Bool { text.utf8.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) } }
        guard numbers.count == 3, numbers.allSatisfy({ $0.utf8.count == 2 && isDigits($0) }),
              Int(numbers[0])! < 24, Int(numbers[1])! < 60, Int(numbers[2])! < 60 else { return written }
        // A fraction is written without zeros at its end.
        if parts.count == 2 { guard (1...6).contains(parts[1].utf8.count), isDigits(parts[1]), parts[1].last != "0" else { return written } }
        return .value(Fragment(sql: "TIMESTAMP '\(day) \(clock)'"))
    }
}
#endif
