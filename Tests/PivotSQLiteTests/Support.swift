// SPDX-License-Identifier: Apache-2.0
#if SQLite
import JSON
import Pivot
import PivotSQLite
import SQLiteSwift
import Testing

/// Six orders: the example of the README.
let orders = """
CREATE TABLE orders (region TEXT, channel TEXT, date TEXT, amount REAL);
INSERT INTO orders VALUES
  ('North', 'Direct',  '2026-01-05', 19.90),
  ('North', 'Direct',  '2026-02-11', 35.10),
  ('North', 'Partner', '2026-01-20', 12.00),
  ('South', 'Direct',  '2026-01-31', 48.50),
  ('South', 'Partner', '2026-02-01', 0.10),
  ('South', 'Partner', '2026-02-28', 0.20);
"""

func database(_ script: String) async throws -> SQLiteDatabase {
    let database = try await SQLiteDatabase.open(.inMemory(), migrations: [])
    try await database.write { transaction throws(SQLiteError) in try transaction.executeScript(script) }
    return database
}

/// Every row of a table as Pivot reads it in memory, with the keys.
func load(_ table: String, key: String = "rowid", from database: SQLiteDatabase) async throws -> (rows: [JSONObject], keys: [Int64]) {
    let rows = try await database.read { transaction throws(SQLiteError) in
        try transaction.query("SELECT \(key), * FROM \"\(table)\" ORDER BY 1", limits: .init(maxRows: 100_000, maxBytes: 16 << 20))
    }
    let objects = try rows.map { row in
        try JSONObject(members: zip(row.columnNames, row.values).dropFirst().map { name, value in
            let json: JSON = switch value {
            case .null: .null
            case .integer(let integer): .number(JSONNumber(integer: integer))
            case .real(let double): try .number(JSONNumber.fromFiniteDouble(double))
            case .text(let text): .string(text)
            case .blob: throw PivotError(.wrongType, at: "rows", "a BLOB")
            }
            return JSONMember(name, value: json)
        })
    }
    return (objects, rows.map { if case .integer(let key) = $0[0] { key } else { -1 } })
}

/// Evaluates on the database and in memory, and expects the same table, the
/// same source rows and the same error.
@discardableResult
func compare(_ definition: PivotDefinition, _ table: String, columns: [PivotSource.Column] = [], in database: SQLiteDatabase,
             sourceLocation: SourceLocation = #_sourceLocation) async throws -> SQLitePivotResult? {
    let (rows, keys) = try await load(table, from: database)
    var expected: Result<PivotResult, PivotError>
    do { expected = .success(try definition.evaluate(PivotSource(columns: columns, rows: rows))) }
    catch let error as PivotError { expected = .failure(error) }
    do {
        let result = try await definition.evaluate(SQLitePivotSource(table: table, columns: columns), in: database)
        guard case .success(var table) = expected else {
            Issue.record("only memory fails: \(expected) for \(definition)", sourceLocation: sourceLocation)
            return nil
        }
        for index in table.rows.indices {
            let wanted = table.rows[index].sourceRows.map { keys[$0] }
            let found = try await result.keys(ofRow: index, in: database)
            #expect(found == wanted, "source rows of row \(index) for \(definition)", sourceLocation: sourceLocation)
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

func compare(_ definition: String, _ table: String = "orders", columns: [PivotSource.Column] = [], in database: SQLiteDatabase,
             sourceLocation: SourceLocation = #_sourceLocation) async throws -> SQLitePivotResult? {
    try await compare(PivotDefinition(json: JSON.parse(definition)), table, columns: columns, in: database, sourceLocation: sourceLocation)
}

func expectFailure(_ code: PivotError.Code, at path: String, _ definition: PivotDefinition, _ source: SQLitePivotSource,
                   in database: SQLiteDatabase, limits: PivotLimits = PivotLimits(), row: Int? = nil,
                   sourceLocation: SourceLocation = #_sourceLocation) async throws {
    do {
        let result = try await definition.evaluate(source, in: database, limits: limits)
        Issue.record("expected \(code), got \(result.table)", sourceLocation: sourceLocation)
    } catch let error as PivotError {
        #expect(error.code == code && error.path == path, "\(error)", sourceLocation: sourceLocation)
        if let row { #expect(error.row == row, sourceLocation: sourceLocation) }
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
