// SPDX-License-Identifier: Apache-2.0
#if Columnar
import Columnar
import JSON
import Pivot
import PivotColumnar
import Testing

/// Random tables and definitions, evaluated by the database and in memory, for
/// every type with a counterpart in JSON. The rows in memory don't come from DuckDB.
@Suite("DuckDB and memory agree")
struct DifferentialTests {
    typealias Definition = PivotDefinition

    static let texts = ["North", "north", "Süd", "Su\u{308}d", "SÜD", "", "5", " ", "😀", "İ", "a\"b", "it's"]
    static let reals = ["0", "1", "-3", "0.1", "0.2", "19.9", "-0.0", "0.3333333333333333", "2.5", "5", "1e-7", "123456789.123456", "1e9"]
    static let hugeReals = ["9007199254740992", "1.152921504606847e18", "1e300", "-1e300"]
    static let floats = ["0", "0.1", "-0.0", "0.33333334", "2.5", "19.9", "16777216", "1e-7"]
    static let decimals = ["0", "0.1", "19.9", "-2.5", "1000", "2.125", "0.333"]
    static let integers = ["1", "-3", "9007199254740993", "9223372036854775807", "-9223372036854775808", "5"]
    static let days = ["2026-01-05", "2026-01-31", "2025-12-29", "2024-02-29", "0001-01-01", "9999-12-31"]
    static let times = ["2026-01-05T00:00:00", "2026-01-05T09:30:00", "2026-01-05T09:30:00.5", "2026-01-05T09:30:00.123456", "2025-12-29T23:59:59",
                        "1969-12-31T23:59:59.999999", "2024-02-29T07:00:00"]
    static let written = ["2026-01-05", "2026-01-05T09:30:00Z", "2026-01-05 23:15", "2026-01-31t09", "2025-12-29T09:59:59+02:00", "2024-02-29",
                          "2026-02-28T00:00", "2026-01-05T7"]
    static let badDates = ["2026-02-30", "2026-1-5", "today", "2026-01-05T"]

    /// Whether the table has the awkward values. Some definitions fail on them, so half of the tables have none.
    static func sample(wild: Bool, _ random: inout SeededGenerator) -> Sample {
        let rows = (0..<Int.random(in: 0...60, using: &random)).map { _ -> [Value] in
            func pick(_ values: [Value]) -> Value {
                Int.random(in: 0..<8, using: &random) == 0 ? .null : values.randomElement(using: &random)!
            }
            return [pick(texts.prefix(5).map(Value.text)), pick(texts.map(Value.text)), pick((wild ? reals + hugeReals : reals).map(Value.real)),
                    pick(floats.map(Value.real)), pick(decimals.map(Value.exact)), pick((0...4).map { .exact("\($0)") }),
                    pick(integers.map(Value.exact)), pick([Value(sql: "true", json: true), Value(sql: "false", json: false)]),
                    pick((wild ? days : Array(days.prefix(4))).map(Value.text)), pick(times.map(Value.text)),
                    pick(times.map { Value(sql: "'\($0)+00:00'", json: .string("\($0)+00:00")) }),
                    pick((wild ? written + badDates : written).map(Value.text))]
        }
        return Sample(columns: [("a", "VARCHAR COLLATE NOCASE"), ("b", "VARCHAR"), ("x", "DOUBLE"), ("f", "FLOAT"), ("m", "DECIMAL(12, 3)"),
                                ("n", "INTEGER"), ("h", "BIGINT"), ("o", "BOOLEAN"), ("d", "DATE"), ("t", "TIMESTAMP"),
                                ("i", "TIMESTAMP WITH TIME ZONE"), ("v", "VARCHAR")], rows: rows)
    }

    static func operand(for column: String, _ random: inout SeededGenerator) throws -> JSON {
        let numbers = ["0", "1", "0.1", "19.9", "19.90000000000000001", "0.33333334", "0.3333333333333333", "5", "-3", "2.5", "2.1249", "-2.5001",
                       "9007199254740993", "9223372036854775808", "1e300", "1e-30", "16777217", "170141183460469231731687303715884105728"]
        let dates = days + times + times.map { "\($0)+00:00" } + ["2026", "2026-01", "2026-01-05T", "2026-01-05T09:30:00.50", "2026-01-05T09:30:00Z",
                                                                  "2026-02-30", "2026-01-05 09:30:00", ""]
        func pick(_ values: [String]) -> String { values.randomElement(using: &random)! }
        // Mostly an operand of the column's kind, otherwise nearly every comparison is an error.
        let kind = Int.random(in: 0..<8, using: &random) == 0 ? "?" : column
        return switch kind {
        case "a", "b": .string(pick(texts))
        case "x", "f", "m", "n", "h": try .number(parsing: pick(numbers))
        case "d", "t", "i", "v": .string(pick(dates))
        case "o": .boolean(Bool.random(using: &random))
        default: try [JSON.null, true, "5", .number(parsing: "5"), "2026-01-05"].randomElement(using: &random)!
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
        let column = ["a", "b", "x", "f", "m", "n", "h", "o", "d", "t", "i", "v"].randomElement(using: &random)!
        let operand = try operand(for: column, &random)
        return switch Int.random(in: 0..<10, using: &random) {
        case 0: .column(column, .isEqual(operand))
        case 1: .column(column, .isNotEqual(operand))
        case 2: .column(column, .isLess(operand))
        case 3: .column(column, .isAtMost(operand))
        case 4: .column(column, .isGreater(operand))
        case 5: .column(column, .isAtLeast(operand))
        case 6: try .column(column, .isOneOf([operand, self.operand(for: column, &random)]))
        case 7: .column(column, .isPresent)
        case 8: .column(["a", "b", "d", "t", "i", column].randomElement(using: &random)!,
                        .contains(["o", "NORTH", "ü", "Ü", "", "5", "T09", "i"].randomElement(using: &random)!, ignoresCase: Bool.random(using: &random)))
        default: .column(column, .isMissing)
        }
    }

    static func definition(_ random: inout SeededGenerator) throws -> Definition {
        func chance(_ one: Int) -> Bool { Int.random(in: 0..<one, using: &random) == 0 }
        var d = Definition()
        if chance(2) { d.filter = try (0..<Int.random(in: 1...2, using: &random)).map { _ in try condition(2, &random) } }
        var dimensions = ["a", "b", "n", "x", "f", "m", "o", "d", "t", "i"], numbers = ["x", "f", "m", "n", "h"]
        if chance(3) {
            d.derive.append(.init("period", from: ["d", "t", "i", "v"].randomElement(using: &random)!, .datePart(Definition.DatePart.allCases.randomElement(using: &random)!)))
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
            d.unpivot = .init([.init("x"), .init("m")], name: "name", value: "value")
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
            .list, .first(by: [.init("d"), .init("x")]), .last(by: [.init("m"), .init("t", descending: true)]),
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
            if chance(3) { d.top = .init(2, of: column, by: "m0", others: !["bin", "o"].contains(column) && chance(2) ? "others" : nil) }
            if chance(4) { d.sort = [.init(column, descending: chance(2))] }
            if chance(4) { d.complete = [.init(column)] }
        }
        return d
    }

    @Test(arguments: 0..<8) func randomDefinitions(seed: Int) async throws {
        var random = SeededGenerator(state: UInt64(seed))
        var compared = 0, reduced = 0
        try await withEngine { engine, folder in
            for round in 0..<12 {
                let sample = Self.sample(wild: round % 2 == 1, &random), rows = try sample.objects()
                let sources = try await sample.write(as: "t\(round)", in: engine, folder: folder)
                for index in 0..<50 {
                    let definition = try Self.definition(&random)
                    guard let result = try await compare(definition, sources[index % 2], rows, in: engine) else { continue }
                    compared += 1
                    if result.rowsRead < rows.count / 2 { reduced += 1 }
                }
            }
        }
        // The definitions that fail say little, and neither do those that read every row.
        #expect(compared > 150 && reduced > 60, "\(compared) compared, \(reduced) reduced")
    }
}
#endif
