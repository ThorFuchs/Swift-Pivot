// SPDX-License-Identifier: Apache-2.0
#if SQLite
import Pivot
import SQLiteSwift

/// What the database says about the source.
struct Table: Sendable {
    /// Quoted, with its schema.
    var name: String
    /// The expression of the key.
    var key: String
    var columnNames: Set<String> = []
    /// The declared types of a `STRICT` table, which are the only ones that SQLite enforces.
    var strictTypes: [String: String] = [:]
    var isUTF8: Bool

    func holdsOnlyIntegers(_ column: String) -> Bool { ["INT", "INTEGER"].contains(strictTypes[column]) }
    func holdsOnlyNumbers(_ column: String) -> Bool { holdsOnlyIntegers(column) || strictTypes[column] == "REAL" }
    func holdsOnlyTexts(_ column: String) -> Bool { strictTypes[column] == "TEXT" }

    /// Returns a ``PivotError`` for a source that can't be used.
    static func read(_ source: SQLitePivotSource, in transaction: SQLiteTransaction) throws(SQLiteError) -> Result<Table, PivotError> {
        func failure(_ code: PivotError.Code, _ path: String, _ message: String) -> Result<Table, PivotError> {
            .failure(PivotError(code, at: path, message))
        }
        let found = try transaction.query("SELECT type, wr, strict FROM pragma_table_list(?) WHERE schema = 'main'", [.text(source.table)])
        guard let entry = found.first else { return failure(.unknownColumn, "table", "The database has no table \(source.table).") }
        let encoding = try transaction.scalar("PRAGMA encoding")
        var table = Table(name: "main.\(quoted(source.table))", key: "", isUTF8: encoding == .text("UTF-8"))
        // Hidden columns of virtual tables are arguments rather than data.
        for column in try transaction.query("SELECT name, upper(type) FROM pragma_table_xinfo(?, 'main') WHERE hidden <> 1", [.text(source.table)]) {
            guard case .text(let name) = column[0] else { continue }
            table.columnNames.insert(name)
            if entry[2] == .integer(1), case .text(let type) = column[1] { table.strictTypes[name] = type }
        }
        if let key = source.key {
            guard table.columnNames.contains(key) else {
                return failure(.unknownColumn, "key", "The source has no column \(key).")
            }
            table.key = quoted(key)
            let check = "SELECT count(*) = count(DISTINCT \(table.key)) AND total(typeof(\(table.key)) <> 'integer') = 0 FROM \(table.name)"
            guard try transaction.scalar(check) == .integer(1) else {
                return failure(.contradiction, "key", "\(key) has to hold a different integer in every row.")
            }
        } else {
            let taken = Set(table.columnNames.map { $0.lowercased() })
            guard entry[0] == .text("table"), entry[1] == .integer(0),
                  let rowid = ["rowid", "_rowid_", "oid"].first(where: { !taken.contains($0) }) else {
                return failure(.contradiction, "key", "\(source.table) has no rowid. Name a column with a different integer in every row.")
            }
            table.key = rowid
        }
        return .success(table)
    }
}
#endif
