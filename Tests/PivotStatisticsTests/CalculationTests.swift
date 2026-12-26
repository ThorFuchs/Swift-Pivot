// SPDX-License-Identifier: Apache-2.0
import Foundation
import JSON
import Pivot
import PivotStatistics
import Testing

/// Examples/calculations.json: rows, definitions and expected results that
/// other clients use too. Scripts/check-calculations.py derives the results
/// without this package.
@Suite("Shared calculations")
struct CalculationTests {
    static let document = try! JSON.parse(String(contentsOf: SchemaTests.root.appending(path: "Examples/calculations.json"), encoding: .utf8))
    static let names = document["examples"]!.arrayValue!.map { $0["name"]!.stringValue! }

    func example(_ name: String) throws -> JSON {
        try #require(Self.document["examples"]!.arrayValue!.first { $0["name"]!.stringValue == name })
    }

    func source(_ example: JSON) throws -> PivotSource {
        let input = Self.document["inputs"]![example["input"]!.stringValue!]!
        let columns = input["columns"]!.arrayValue!.map {
            PivotSource.Column($0["name"]!.stringValue!, unit: $0["unit"]?.stringValue, isAdditive: $0["isAdditive"].map { $0 == true })
        }
        return try PivotSource(columns: columns, json: input["rows"]!)
    }

    @Test(arguments: names) func definitionSurvivesJSON(name: String) throws {
        let json = try example(name)["pipeline"]!
        #expect(try SchemaTests.fitsSchema(json))
        let pipeline = try PivotPipeline(json: json)
        let written = try JSON.parse(pipeline.json.description)
        #expect(written == json)
        #expect(try PivotPipeline(json: written) == pipeline)
    }

    @Test(arguments: names) func resultIsTheExpectedOne(name: String) throws {
        let example = try example(name), source = try source(example)
        let pipeline = try PivotPipeline(json: example["pipeline"]!)
        if let expected = example["expectedError"] {
            let error = #expect(throws: PivotError.self) { try pipeline.evaluate(source) }
            #expect(error?.code.rawValue == expected["code"]!.stringValue)
            #expect(error?.path == expected["path"]!.stringValue)
            #expect(try error?.row == expected["row"]!.numberValue!.integer(as: Int.self))
            return
        }
        let expected = example["expected"]!, result = try pipeline.evaluate(source), table = result.table
        #expect(try PivotPipeline(json: JSON.parse(pipeline.json.description)).evaluate(source) == result)

        let columns = expected["columns"]!.arrayValue!
        #expect(table.columns.map(\.name) == columns.map { $0["name"]!.stringValue! })
        for (column, wanted) in zip(table.columns, columns) {
            if let unit = wanted["unit"] { #expect(column.unit == unit.stringValue, "\(column.name)") }
            if let isAdditive = wanted["isAdditive"] { #expect(column.isAdditive == (isAdditive == true), "\(column.name)") }
            if let isRounded = wanted["isRounded"] { #expect(column.isRounded == (isRounded == true), "\(column.name)") }
        }

        let rows = expected["rows"]!.arrayValue!
        #expect(table.rows.count == rows.count)
        for (index, wanted) in rows.enumerated().prefix(table.rows.count) {
            #expect(try table.rows[index].sourceRows == wanted["sourceRows"]!.arrayValue!.map { try $0.numberValue!.integer(as: Int.self) })
            for column in table.columns.map(\.name) {
                let value = table[index, column], other = wanted["values"]![column]
                if let tolerance = example["tolerance"]?[column]?.double, let value, let other {
                    #expect(abs(value.double - other.double) <= tolerance * abs(other.double), "\(column) in row \(index)")
                } else {
                    // The text, so that 12.10 and 12.1 differ, and null and no value.
                    #expect(value?.description == other?.description, "\(column) in row \(index)")
                }
            }
        }

        func count(_ member: String) throws -> Int { try expected[member]?.numberValue?.integer(as: Int.self) ?? 0 }
        #expect(try table.filteredRows == count("filteredRows"))
        #expect(try table.rowsOutsideBins == count("rowsOutsideBins"))
        if case .statistics(let statistics) = result.steps.last { #expect(try statistics.rowsWithoutValue == count("rowsWithoutValue")) }
    }

    /// The groups follow the rows. What belongs to a group doesn't depend on their order.
    @Test func reversedRowsReverseTheGroups() throws {
        let example = try example("sum-by-region-and-channel"), pipeline = try PivotPipeline(json: example["pipeline"]!)
        var source = try source(example)
        let table = try pipeline.evaluate(source).table
        source.rows.reverse()
        let reversed = try pipeline.evaluate(source).table
        #expect(reversed.rows.map(\.values) == table.rows.map(\.values).reversed())
        #expect(reversed.rows.map(\.sourceRows) == [[0, 1], [2], [3], [4, 5]])
    }
}
