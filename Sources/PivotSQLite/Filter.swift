// SPDX-License-Identifier: Apache-2.0
#if SQLite
import JSON
import Pivot
import SQLiteSwift

/// A piece of SQL with its values.
struct Fragment: Sendable {
    var sql: String
    var values: [SQLiteRawValue] = []

    static func joined(_ parts: [Fragment], by separator: String) -> Fragment {
        Fragment(sql: parts.map(\.sql).joined(separator: separator), values: parts.flatMap(\.values))
    }
}

/// From here on not every integer is a `Double`, and the shortest decimal of
/// a `Double` is no longer always its value.
let firstInexactInteger = 9_007_199_254_740_992

/// Conditions as SQL that is 1 or 0, never `NULL`.
struct FilterCompiler {
    typealias Condition = PivotDefinition.Condition

    let table: Table

    /// `passes` holds for the rows to keep. `needsMemory` holds for a row whose
    /// test SQLite can't judge like Pivot, usually because a text is compared
    /// with a number, which is an error; nil if there can't be any.
    struct Compiled {
        var passes: Fragment
        var needsMemory: Fragment?
    }

    /// Nil if the conditions have to be tested in memory.
    func compile(_ conditions: [Condition]) -> Compiled? {
        // SQLite bounds the depth of an expression, and a long chain is deep.
        guard Self.size(of: conditions) <= 200 else { return nil }
        return all(conditions)
    }

    private static func size(of conditions: [Condition]) -> Int {
        conditions.reduce(0) { sum, condition in
            switch condition {
            case .column(_, .isOneOf(let operands)): sum + 1 + operands.count
            case .column: sum + 1
            case .any(let list), .all(let list): sum + 1 + size(of: list)
            case .not(let inner): sum + 1 + size(of: [inner])
            }
        }
    }

    private func compile(_ condition: Condition) -> Compiled? {
        switch condition {
        case .column(let column, let test): return compile(column, test)
        case .not(let inner):
            guard var compiled = compile(inner) else { return nil }
            compiled.passes.sql = "NOT \(compiled.passes.sql)"
            return compiled
        case .all(let list): return all(list)
        case .any(let list): return chain(list, by: " OR ", reaching: "NOT ")
        }
    }

    private func all(_ list: [Condition]) -> Compiled? { chain(list, by: " AND ", reaching: "") }

    /// Like Pivot, a condition is only tested if the ones before it haven't decided.
    private func chain(_ list: [Condition], by separator: String, reaching prefix: String) -> Compiled? {
        var passes: [Fragment] = [], exceptions: [Fragment] = []
        for condition in list {
            guard let compiled = compile(condition) else { return nil }
            if let exception = compiled.needsMemory {
                let before = passes.map { Fragment(sql: prefix + $0.sql, values: $0.values) }
                exceptions.append(wrapped(.joined(before + [exception], by: " AND ")))
            }
            passes.append(compiled.passes)
        }
        return Compiled(passes: wrapped(.joined(passes, by: separator)),
                        needsMemory: exceptions.isEmpty ? nil : wrapped(.joined(exceptions, by: " OR ")))
    }

    private func wrapped(_ fragment: Fragment) -> Fragment { Fragment(sql: "(\(fragment.sql))", values: fragment.values) }

    private func compile(_ column: String, _ test: Condition.Test) -> Compiled? {
        let name = quoted(column)
        switch test {
        case .isPresent: return Compiled(passes: Fragment(sql: "(\(name) IS NOT NULL)"))
        case .isMissing: return Compiled(passes: Fragment(sql: "(\(name) IS NULL)"))
        case .isEqual(let operand): return equals(column, operand)
        case .isNotEqual(let operand):
            guard var compiled = equals(column, operand) else { return nil }
            compiled.passes.sql = "NOT \(compiled.passes.sql)"
            return compiled
        case .isOneOf(let operands):
            guard !operands.isEmpty else { return Compiled(passes: Fragment(sql: "(0)")) }
            var parts: [Compiled] = []
            for operand in operands {
                guard let compiled = equals(column, operand) else { return nil }
                parts.append(compiled)
            }
            return Compiled(passes: wrapped(.joined(parts.map(\.passes), by: " OR ")),
                            needsMemory: parts.compactMap(\.needsMemory).first)
        case .contains(let text, let ignoresCase): return contains(column, text, ignoresCase: ignoresCase)
        case .isLess(let operand): return compare(column, "<", operand)
        case .isAtMost(let operand): return compare(column, "<=", operand)
        case .isGreater(let operand): return compare(column, ">", operand)
        case .isAtLeast(let operand): return compare(column, ">=", operand)
        }
    }

    private func equals(_ column: String, _ operand: JSON) -> Compiled? {
        // Nothing in a table equals these, and `null` counts as no value.
        guard operand.stringValue != nil || operand.numberValue != nil else { return Compiled(passes: Fragment(sql: "(0)")) }
        return test(column, "=", operand).map { Compiled(passes: $0, needsMemory: imprecise(column, operand)) }
    }

    private func compare(_ column: String, _ comparison: String, _ operand: JSON) -> Compiled? {
        // Texts are ordered by their bytes, which is Pivot's order only in UTF-8.
        if operand.stringValue != nil, !table.isUTF8 { return nil }
        guard let passes = test(column, comparison, operand) else { return nil }
        let name = quoted(column)
        let isText = operand.stringValue != nil
        var exceptions = [imprecise(column, operand)].compactMap { $0 }
        if !(isText ? table.holdsOnlyTexts(column) : table.holdsOnlyNumbers(column)) {
            exceptions.append(Fragment(sql: "(\(name) IS NOT NULL AND NOT \(kind(name, isText: isText)))"))
        }
        return Compiled(passes: passes, needsMemory: exceptions.isEmpty ? nil : wrapped(.joined(exceptions, by: " OR ")))
    }

    private func contains(_ column: String, _ text: String, ignoresCase: Bool) -> Compiled {
        let name = quoted(column)
        var exceptions: [Fragment] = []
        if !table.holdsOnlyTexts(column) {
            exceptions.append(Fragment(sql: "(\(name) IS NOT NULL AND NOT \(kind(name, isText: true)))"))
        }
        if ignoresCase {
            // SQLite only knows the lowercase of ASCII. Any other text has more bytes than characters.
            exceptions.append(Fragment(sql: "(\(kind(name, isText: true)) AND length(CAST(\(name) AS BLOB)) <> length(\(name)))"))
        }
        let (whole, part) = ignoresCase ? ("lower(\(name))", text.simpleLowercase) : (name, text)
        return Compiled(passes: Fragment(sql: "(\(kind(name, isText: true)) AND instr(\(whole), ?) > 0)", values: [.text(Array(part.utf8))]),
                        needsMemory: exceptions.isEmpty ? nil : wrapped(.joined(exceptions, by: " OR ")))
    }

    private func kind(_ name: String, isText: Bool) -> String {
        isText ? "(typeof(\(name)) = 'text')" : "(typeof(\(name)) IN ('integer', 'real'))"
    }

    /// The test of the type also keeps SQLite from converting the text '5' to the number 5.
    private func test(_ column: String, _ comparison: String, _ operand: JSON) -> Fragment? {
        let name = quoted(column)
        if let text = operand.stringValue {
            return Fragment(sql: "(\(kind(name, isText: true)) AND \(name) COLLATE BINARY \(comparison) ?)", values: [.text(Array(text.utf8))])
        }
        guard let number = operand.numberValue, let value = Self.exact(number) else { return nil }
        return Fragment(sql: "(\(kind(name, isText: false)) AND \(name) \(comparison) ?)", values: [value])
    }

    /// Next to an integer that large, a `REAL` compares by its value and not by its decimal.
    private func imprecise(_ column: String, _ operand: JSON) -> Fragment? {
        guard let integer = operand.numberValue.flatMap(Self.integer), integer.magnitude >= firstInexactInteger,
              !table.holdsOnlyIntegers(column) else { return nil }
        let name = quoted(column)
        return Fragment(sql: "(typeof(\(name)) = 'real' AND abs(\(name)) >= \(firstInexactInteger))")
    }

    private static func integer(_ number: JSONNumber) -> Int64? { try? number.integer(as: Int64.self) }

    /// The number as SQLite compares it, if that is the same number.
    private static func exact(_ number: JSONNumber) -> SQLiteRawValue? {
        if let integer = integer(number) { return .integer(integer) }
        guard let double = try? number.doubleValue(policy: .rounded), abs(double) < Double(firstInexactInteger),
              let decimal = try? JSONNumber.fromFiniteDouble(double), decimal == number else { return nil }
        return .real(double)
    }
}

func quoted(_ name: String) -> String { "\"" + name.replacing("\"", with: "\"\"") + "\"" }
#endif
