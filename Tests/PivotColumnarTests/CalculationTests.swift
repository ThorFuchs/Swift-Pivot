// SPDX-License-Identifier: Apache-2.0
#if Columnar
import Columnar
import Foundation
import JSON
import Pivot
import PivotColumnar
import Testing

/// The exact examples of Examples/calculations.json on a table. Estimates
/// don't run in DuckDB, and no column holds the numbers and texts of the example with a mistake.
@Suite("Shared calculations in DuckDB")
struct CalculationTests {
    static let document = try! JSON.parse(String(
        contentsOf: URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Examples/calculations.json"), encoding: .utf8)).objectValue!
    static let names = document["examples"]!.arrayValue!.map(\.objectValue!)
        .filter { $0["expectedError"] == nil && $0["pipeline"]!.objectValue!["steps"]!.arrayValue![0].objectValue!["pivot"] != nil }.map { $0["name"]!.stringValue! }

    @Test func thereAreExactExamples() { #expect(Self.names.count == 10) }

    @Test(arguments: names) func resultIsTheExpectedOne(name: String) async throws {
        let example = try #require(Self.document["examples"]!.arrayValue!.map(\.objectValue!).first { $0["name"]!.stringValue == name })
        let input = Self.document["inputs"]!.objectValue![example["input"]!.stringValue!]!.objectValue!
        let columns = input["columns"]!.arrayValue!.map(\.objectValue!).map {
            PivotSource.Column($0["name"]!.stringValue!, unit: $0["unit"]?.stringValue, isAdditive: $0["isAdditive"].map { $0 == true })
        }
        // Every column of the examples holds numbers or texts. A DOUBLE doesn't keep how a number was written.
        let rows = input["rows"]!.arrayValue!.map(\.objectValue!), members = rows[0].map(\.key.string)
        let types = members.map { name in rows.contains { $0[name]?.stringValue != nil } ? "VARCHAR" : "DOUBLE" }
        let values = rows.map { row in
            "(" + members.map { name in row[name]!.stringValue.map { "'\($0)'" } ?? row[name]!.description }.joined(separator: ", ") + ")"
        }
        let engine = try ColumnarEngine()
        try await engine.query("CREATE TABLE input (\(zip(members, types).map { "\"\($0)\" \($1)" }.joined(separator: ", ")))")
        try await engine.query("INSERT INTO input VALUES \(values.joined(separator: ", "))")

        let pipeline = example["pipeline"]!.objectValue!, step = pipeline["steps"]!.arrayValue![0].objectValue!["pivot"]!.objectValue!
        var definition = try PivotDefinition(json: .object(JSONObject(members: [JSONMember("version", value: 1)] + Array(step))))
        if let digits = pipeline["digits"] { definition.digits = try digits.numberValue!.integer(as: Int.self) }

        let expected = example["expected"]!.objectValue!
        let result = try await definition.evaluate(.init(table: "input", columns: columns), in: engine)
        let wanted = expected["rows"]!.arrayValue!.map(\.objectValue!)
        #expect(try result.table.objects() == wanted.map { $0["values"]!.objectValue! })
        for (index, row) in wanted.enumerated().prefix(result.table.rows.count) {
            let keys = try row["sourceRows"]!.arrayValue!.map { try $0.numberValue!.integer(as: Int64.self) }
            #expect(try await result.keys(ofRow: index, in: engine) == keys, "row \(index)")
        }
        #expect(try result.table.filteredRows == expected["filteredRows"]?.numberValue?.integer(as: Int.self) ?? 0)
    }
}
#endif
