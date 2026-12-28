// SPDX-License-Identifier: Apache-2.0
#if Columnar
import Columnar
import Foundation
import JSON
import Pivot
import PivotColumnar
import Testing

/// A value for DuckDB, and what it has to be in JSON.
struct Value: Sendable {
    let sql: String
    let json: JSON

    static let null = Value(sql: "NULL", json: .null)

    static func text(_ text: String) -> Value { Value(sql: "'" + text.replacing("'", with: "''") + "'", json: .string(text)) }

    /// A number of a `DOUBLE` or `FLOAT` column.
    static func real(_ text: String) -> Value {
        Value(sql: "'\(text)'", json: try! .number(.fromFiniteDouble(Double(text)! + 0)))
    }

    static func exact(_ text: String) -> Value { Value(sql: "'\(text)'", json: try! .number(parsing: text)) }
}

/// A table whose rows are known without DuckDB. The key of a row is its position.
struct Sample {
    var columns: [(name: String, type: String)]
    var rows: [[Value]]

    func objects() throws -> [JSONObject] {
        try rows.map { row in try JSONObject(members: zip(columns, row).map { JSONMember($0.name, value: $1.json) }) }
    }

    /// Makes the table, and the same rows as two Parquet files.
    func write(as name: String, in engine: ColumnarEngine, folder: String) async throws -> [ColumnarPivotSource] {
        try await engine.query("CREATE TABLE \(name) (\(columns.map { "\"\($0.name)\" \($0.type)" }.joined(separator: ", ")))")
        if !rows.isEmpty {
            let values = rows.map { "(" + $0.map(\.sql).joined(separator: ", ") + ")" }
            try await engine.query("INSERT INTO \(name) VALUES \(values.joined(separator: ", "))")
        }
        let paths = [1, 2].map { "\(folder)/\(name)-\($0).parquet" }, half = rows.count / 3
        try await engine.writeParquet("SELECT * FROM \(name) WHERE rowid < \(half) ORDER BY rowid", to: paths[0])
        try await engine.writeParquet("SELECT * FROM \(name) WHERE rowid >= \(half) ORDER BY rowid", to: paths[1])
        return [ColumnarPivotSource(table: name), ColumnarPivotSource(parquet: paths)]
    }
}

/// Runs with an engine that can write to a folder of its own.
func withEngine(_ body: (ColumnarEngine, _ folder: String) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "PivotColumnar-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try await body(ColumnarEngine(.init(folders: [folder.path(percentEncoded: false)])), folder.path(percentEncoded: false))
}

/// Six orders: the example of the README.
let orders = Sample(
    columns: [("region", "VARCHAR"), ("channel", "VARCHAR"), ("date", "DATE"), ("amount", "DOUBLE")],
    rows: [
        ("North", "Direct", "2026-01-05", "19.9"), ("North", "Direct", "2026-02-11", "35.1"), ("North", "Partner", "2026-01-20", "12"),
        ("South", "Direct", "2026-01-31", "48.5"), ("South", "Partner", "2026-02-01", "0.1"), ("South", "Partner", "2026-02-28", "0.2"),
    ].map { [.text($0.0), .text($0.1), .text($0.2), .real($0.3)] })

/// Evaluates on the database and in memory, and expects the same table, the
/// same source rows and the same error.
@discardableResult
func compare(_ definition: PivotDefinition, _ source: ColumnarPivotSource, _ rows: [JSONObject], in engine: ColumnarEngine,
             sourceLocation: SourceLocation = #_sourceLocation) async throws -> ColumnarPivotResult? {
    var expected: Result<PivotResult, PivotError>
    do { expected = .success(try definition.evaluate(PivotSource(columns: source.columns, rows: rows))) }
    catch let error as PivotError { expected = .failure(error) }
    do {
        let result = try await definition.evaluate(source, in: engine)
        guard case .success(var table) = expected else {
            Issue.record("only memory fails: \(expected) for \(definition)", sourceLocation: sourceLocation)
            return nil
        }
        for index in table.rows.indices {
            let found = try await result.keys(ofRow: index, in: engine)
            #expect(found == table.rows[index].sourceRows.map(Int64.init), "source rows of row \(index) for \(definition)", sourceLocation: sourceLocation)
            table.rows[index].sourceRows = []
        }
        #expect(result.table == table, "\(definition)", sourceLocation: sourceLocation)
        return result
    } catch let error as PivotError {
        guard case .failure(let wanted) = expected else {
            Issue.record("only the database fails: \(error) for \(definition)", sourceLocation: sourceLocation)
            return nil
        }
        #expect(error.code == wanted.code && error.path == wanted.path, "\(error) instead of \(wanted) for \(definition)",
                sourceLocation: sourceLocation)
        return nil
    }
}

func expectFailure(_ code: PivotError.Code, at path: String, _ definition: PivotDefinition, _ source: ColumnarPivotSource,
                   in engine: ColumnarEngine, limits: PivotLimits = PivotLimits(), row: Int? = nil,
                   sourceLocation: SourceLocation = #_sourceLocation) async throws {
    do {
        let result = try await definition.evaluate(source, in: engine, limits: limits)
        Issue.record("expected \(code), got \(result.table)", sourceLocation: sourceLocation)
    } catch let error as PivotError {
        #expect(error.code == code && error.path == path, "\(error)", sourceLocation: sourceLocation)
        if let row { #expect(error.row == row, "\(error)", sourceLocation: sourceLocation) }
    }
}

/// SplitMix64, so that a failure can be repeated.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
#endif
