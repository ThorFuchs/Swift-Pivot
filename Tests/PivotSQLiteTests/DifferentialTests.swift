// SPDX-License-Identifier: Apache-2.0
#if SQLite
import JSON
import Pivot
import PivotSQLite
import SQLiteSwift
import Testing

/// Random tables and definitions, evaluated by the database and in memory.
/// The values are the ones where SQLite and Pivot could part: numbers next to
/// 2^53, integers next to equal REALs, texts that look like numbers, sums
/// that binary fractions miss and dates with and without a time.
@Suite("SQLite and memory agree")
struct DifferentialTests {
    typealias Definition = PivotDefinition

    static let texts = ["North", "north", "Süd", "Su\u{308}d", "", "5", "5.0", " ", "😀", "z", "a\"b"]
    static let numbers: [SQLiteValue] = [
        .integer(0), .integer(1), .real(1), .integer(-3), .real(0.1), .real(0.2), .real(19.9), .real(-0.0), .real(1.0 / 3),
        .real(2.5), .integer(5), .real(1e-7), .real(123_456_789.123456), .real(1e9),
    ]
    static let hugeNumbers: [SQLiteValue] = [
        .integer(9_007_199_254_740_992), .real(9_007_199_254_740_992), .integer(9_007_199_254_740_993),
        .integer(1 << 60), .real(1.152921504606847e18), .integer(1_152_921_504_606_847_000), .integer(.max), .integer(.min), .real(1e300),
    ]
    static let dates = ["2026-01-05", "2026-01-05T09:30:00Z", "2026-01-05 23:15", "2026-01-31t09", "2025-12-29T09:59:59+02:00",
                        "2024-02-29", "2026-02-28T00:00", "2026-01-05T09:31:00Z", "2026-01-05T7"]
    static let badDates = ["2026-02-30", "2026-1-5", "today", "2026-01-05T"]

    /// Whether the table has the awkward values. Most definitions fail on them, so half of the tables have none.
    static func fill(_ name: String, wild: Bool, strict: Bool, _ random: inout SeededGenerator) -> (create: String, rows: [[SQLiteValue]]) {
        let rows = (0..<Int.random(in: 0...60, using: &random)).map { _ -> [SQLiteValue] in
            func pick(_ values: [SQLiteValue]) -> SQLiteValue {
                Int.random(in: 0..<8, using: &random) == 0 ? .null : values.randomElement(using: &random)!
            }
            let numbers = wild && Bool.random(using: &random) ? Self.numbers + Self.hugeNumbers : Self.numbers
            let texts = Self.texts.map(SQLiteValue.text)
            return [pick(Array(texts.prefix(5))), pick(wild ? texts + Self.numbers + Self.hugeNumbers : texts), pick(numbers),
                    pick(wild ? numbers + [.text("5"), .text("x")] : numbers),
                    pick((0...4).map { .integer($0) }),
                    pick((wild ? Self.dates + Self.badDates : Self.dates).map(SQLiteValue.text))]
        }
        let types = strict ? ["TEXT", "ANY", "REAL", "ANY", "INTEGER", "TEXT"]
            : ["TEXT COLLATE NOCASE", "", "REAL", wild ? "NUMERIC" : "", "INTEGER", "TEXT"]
        let columns = zip(["a", "b", "x", "y", "n", "d"], types).map { "\($0) \($1)" }.joined(separator: ", ")
        return ("CREATE TABLE \(name) (\(columns))\(strict ? " STRICT" : "")", rows)
    }

    static func operand(_ random: inout SeededGenerator) throws -> JSON {
        let numbers = ["0", "1", "0.1", "19.9", "19.90000000000000001", "5", "-3", "9007199254740993", "1152921504606846976",
                       "1152921504606847000", "9223372036854775808", "0.3333333333333333", "2.5"]
        return switch Int.random(in: 0..<12, using: &random) {
        case 0..<5: .string(texts.randomElement(using: &random)!)
        case 5..<11: try .number(parsing: numbers.randomElement(using: &random)!)
        default: [JSON.null, .boolean(true)].randomElement(using: &random)!
        }
    }

    static func condition(_ depth: Int, _ random: inout SeededGenerator) throws -> Definition.Condition {
        func list() throws -> [Definition.Condition] {
            try (0..<Int.random(in: 1...3, using: &random)).map { _ in try condition(depth - 1, &random) }
        }
        switch depth == 0 ? 9 : Int.random(in: 0..<10, using: &random) {
        case 0: return try .any(list())
        case 1: return try .all(list())
        case 2: return try .not(condition(depth - 1, &random))
        default: break
        }
        let column = ["a", "b", "x", "y", "n", "d"].randomElement(using: &random)!
        // Mostly an operand of the column's kind, otherwise nearly every comparison is an error.
        let number: JSON = try .number(parsing: ["0", "1", "2.5", "19.9", "1152921504606846976"].randomElement(using: &random)!)
        let fitting: JSON = ["a", "d"].contains(column) ? .string(["North", "2026", "5"].randomElement(using: &random)!) : number
        let operand = Int.random(in: 0..<5, using: &random) == 0 ? try operand(&random) : fitting
        return switch Int.random(in: 0..<10, using: &random) {
        case 0: .column(column, .isEqual(operand))
        case 1: .column(column, .isNotEqual(operand))
        case 2: .column(column, .isLess(operand))
        case 3: .column(column, .isAtMost(operand))
        case 4: .column(column, .isGreater(operand))
        case 5: .column(column, .isAtLeast(operand))
        case 6: try .column(column, .isOneOf([operand, self.operand(&random)]))
        case 7: .column(column, .isPresent)
        case 8: .column(Int.random(in: 0..<5, using: &random) == 0 ? column : "a",
                        .contains(["o", "NORTH", "ü", "Ü", "", "5"].randomElement(using: &random)!, ignoresCase: Bool.random(using: &random)))
        default: .column(column, .isMissing)
        }
    }

    static func definition(_ random: inout SeededGenerator) throws -> Definition {
        func chance(_ one: Int) -> Bool { Int.random(in: 0..<one, using: &random) == 0 }
        var d = Definition()
        if chance(2) { d.filter = try (0..<Int.random(in: 1...2, using: &random)).map { _ in try condition(2, &random) } }
        var dimensions = ["a", "b", "n", "x"], numbers = ["x", "y", "n"]
        if chance(3) {
            d.derive.append(.init("period", from: "d", .datePart(Definition.DatePart.allCases.randomElement(using: &random)!)))
            dimensions.append("period")
        }
        if chance(4) {
            d.derive.append(.init("bin", from: "x", .bin(.init(.width(JSONNumber(integer: 10), origin: JSONNumber(integer: 0))))))
            dimensions.append("bin")
        }
        if chance(4) {
            d.derive.append(.init("product", from: "x", .arithmetic(.multiply, .column("n"))))
            numbers.append("product")
        }
        if chance(6) {
            d.derive.append(.init("text", from: "a", .join(with: ["n"], separator: "-")))
            dimensions.append("text")
        }
        if chance(6) {
            d.derive.append(.init("size", from: "x", chance(2) ? .absolute : .round(to: JSONNumber(integer: 5))))
            numbers.append("size")
        }
        if chance(6) {
            d.derive.append(.init("class", from: "n", .recode([.init([0, 1], as: "low"), .init([.null], as: "none")], unlisted: .keep)))
            dimensions.append("class")
        }
        if chance(12) {
            d.unpivot = .init([.init("x"), .init("n")], name: "name", value: "value")
            d.derive = []
            d.filter = []
            (dimensions, numbers) = (["a", "name"], ["value"])
        }
        if chance(10) {
            d.select = Array(dimensions.shuffled(using: &random).prefix(2))
            return d
        }
        d.groupBy = Array(dimensions.shuffled(using: &random).prefix(Int.random(in: 0...2, using: &random)))
        let quarter = try JSONNumber(parsing: "0.25")
        let operations: [Definition.Measure.Operation] = [
            .count, .countDistinct, .sum, .sum, .mean, .min, .max, .median, .quantile(probability: quarter, .weibull),
            .quantile(probability: quarter, .inverseCDF), .variance(.sample), .standardDeviation(.population),
            .lowerWhisker(reach: JSONNumber(integer: 1), .linear), .upperWhisker(reach: JSONNumber(integer: 1), .linear),
            .list, .first(by: [.init("d"), .init("y")]), .last(by: [.init("y"), .init("d", descending: true)]),
        ]
        for index in 0..<Int.random(in: 1...3, using: &random) {
            let operation = operations.randomElement(using: &random)!
            let isAny = [.count, .countDistinct, .min, .max].contains(operation)
            let column = isAny && chance(2) ? dimensions.filter { $0 != "bin" }.randomElement(using: &random)! : numbers.randomElement(using: &random)!
            d.measures.append(.init("m\(index)", operation, of: operation == .count && chance(2) ? nil : column,
                                    weight: operation == .mean && d.unpivot == nil && chance(3) ? "n" : nil,
                                    filter: try d.unpivot == nil && chance(5) ? [condition(1, &random)] : [],
                                    empty: chance(5) ? JSONNumber(integer: -1) : nil))
        }
        if let column = d.groupBy.first {
            if chance(3) { d.top = .init(2, of: column, by: "m0", others: column != "bin" && chance(2) ? "others" : nil) }
            if chance(4) { d.sort = [.init(column, descending: chance(2))] }
            if chance(4) { d.complete = [.init(column)] }
        }
        return d
    }

    @Test(arguments: 0..<8) func randomDefinitions(seed: Int) async throws {
        var random = SeededGenerator(state: UInt64(seed))
        let database = try await SQLiteDatabase.open(.inMemory(), migrations: [])
        var compared = 0, reduced = 0
        for round in 0..<24 {
            let name = "t\(round)"
            let (create, rows) = Self.fill(name, wild: round % 2 == 1, strict: round % 4 >= 2, &random)
            try await database.write { transaction throws(SQLiteError) in
                try transaction.execute(create)
                // Gaps, so that a key isn't mistaken for a position.
                for (index, row) in rows.enumerated() {
                    try transaction.execute("INSERT INTO \(name) (rowid, a, b, x, y, n, d) VALUES (?, ?, ?, ?, ?, ?, ?)",
                                            [.integer(Int64(index * 3 - 20))] + row)
                }
            }
            for _ in 0..<25 {
                let definition = try Self.definition(&random)
                guard let result = try await compare(definition, name, in: database) else { continue }
                compared += 1
                if result.rowsRead < rows.count / 2 { reduced += 1 }
            }
        }
        // The definitions that fail say little, and neither do those that read every row.
        #expect(compared > 150 && reduced > 60, "\(compared) compared, \(reduced) reduced")
        await database.close()
    }
}
#endif
