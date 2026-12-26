// SPDX-License-Identifier: Apache-2.0
#if SQLite
import Foundation
import JSON
import Pivot
import PivotSQLite
import SQLiteSwift
import Testing

/// The exact examples of Examples/calculations.json on a table. Estimates
/// don't run in SQLite, and a table doesn't keep how a number was written.
@Suite("Shared calculations in SQLite")
struct CalculationTests {
    static let document = try! JSON.parse(String(
        contentsOf: URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Examples/calculations.json"), encoding: .utf8)).objectValue!
    static let names = document["examples"]!.arrayValue!.map(\.objectValue!)
        .filter { $0["pipeline"]!.objectValue!["steps"]!.arrayValue![0].objectValue!["pivot"] != nil }.map { $0["name"]!.stringValue! }

    @Test func thereAreExactExamples() { #expect(Self.names.count == 11) }

    @Test(arguments: names) func resultIsTheExpectedOne(name: String) async throws {
        let example = try #require(Self.document["examples"]!.arrayValue!.map(\.objectValue!).first { $0["name"]!.stringValue == name })
        let input = Self.document["inputs"]!.objectValue![example["input"]!.stringValue!]!.objectValue!
        let columns = input["columns"]!.arrayValue!.map(\.objectValue!).map {
            PivotSource.Column($0["name"]!.stringValue!, unit: $0["unit"]?.stringValue, isAdditive: $0["isAdditive"].map { $0 == true })
        }
        // Without a type, a column keeps numbers and texts as they are. Row 0 has the key 1.
        let rows = input["rows"]!.arrayValue!.map(\.objectValue!), members = rows[0].map(\.key.string)
        let values = rows.map { row in
            "(" + members.map { row[$0]!.stringValue.map { "'\($0)'" } ?? row[$0]!.description }.joined(separator: ", ") + ")"
        }
        let database = try await database("""
            CREATE TABLE input (\(members.joined(separator: ", ")));
            INSERT INTO input VALUES \(values.joined(separator: ", "));
            """)

        let pipeline = example["pipeline"]!.objectValue!, step = pipeline["steps"]!.arrayValue![0].objectValue!["pivot"]!.objectValue!
        var definition = try PivotDefinition(json: .object(JSONObject(members: [JSONMember("version", value: 1)] + Array(step))))
        if let digits = pipeline["digits"] { definition.digits = try digits.numberValue!.integer(as: Int.self) }

        if let expected = example["expectedError"]?.objectValue {
            let path = expected["path"]!.stringValue!.replacing("steps[0].pivot.", with: "")
            try await expectFailure(.init(rawValue: expected["code"]!.stringValue!), at: path, definition, .init(table: "input", columns: columns),
                                    in: database, row: expected["row"]!.numberValue!.integer(as: Int.self) + 1)
            return
        }
        let expected = example["expected"]!.objectValue!
        let result = try await definition.evaluate(.init(table: "input", columns: columns), in: database)
        let wanted = expected["rows"]!.arrayValue!.map(\.objectValue!)
        #expect(try result.table.objects() == wanted.map { $0["values"]!.objectValue! })
        for (index, row) in wanted.enumerated().prefix(result.table.rows.count) {
            let keys = try row["sourceRows"]!.arrayValue!.map { try $0.numberValue!.integer(as: Int64.self) + 1 }
            #expect(try await result.keys(ofRow: index, in: database) == keys, "row \(index)")
        }
        #expect(try result.table.filteredRows == expected["filteredRows"]?.numberValue?.integer(as: Int.self) ?? 0)
    }
}
#endif
