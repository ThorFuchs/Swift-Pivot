// Evaluates a pipeline on rows, both read from JSON files, and prints the table as JSON:
//
//     swift run evaluate pipeline.json rows.json
import Foundation
import JSON
import Pivot
import PivotStatistics

guard CommandLine.arguments.count == 3 else {
    print("usage: evaluate pipeline.json rows.json")
    exit(2)
}
func read(_ index: Int) throws -> JSON {
    try JSON.parse(Data(contentsOf: URL(filePath: CommandLine.arguments[index])))
}

do {
    let table = try PivotPipeline(json: read(1)).evaluate(PivotSource(json: read(2))).table
    let rows = table.rows.map { row -> JSON in
        ["values": .array(row.values.map { $0 ?? .null }), "sourceRows": .array(row.sourceRows.map { .number(JSONNumber(integer: $0)) })]
    }
    print(["columns": .array(table.columns.map { .string($0.name) }), "rows": .array(rows)] as JSON)
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
