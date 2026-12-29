// SPDX-License-Identifier: Apache-2.0
#if Columnar
import Columnar
import Pivot

/// What the database says about the source.
struct Table: Sendable {
    /// Stands after `FROM`.
    let sql: String
    let columns: [String: Column]
    /// The expression of the key.
    var key: String

    var columnNames: Set<String> { Set(columns.keys) }

    static func read(_ source: ColumnarPivotSource, in engine: isolated ColumnarEngine) throws -> Table {
        let described = try engine.query("DESCRIBE SELECT * FROM \(source.sql)")
        var columns: [String: Column] = [:]
        for row in 0..<described.rowCount {
            guard case .text(let name) = described.columns[0].values[row], case .text(let type) = described.columns[1].values[row] else { continue }
            columns[name] = Column(name: name, type: type)
        }
        var table = Table(sql: source.sql, columns: columns, key: "")
        table.key = try table.key(of: source, in: engine)
        return table
    }

    private func key(of source: ColumnarPivotSource, in engine: isolated ColumnarEngine) throws -> String {
        if let name = source.key {
            guard let column = columns[name] else { throw PivotError(.unknownColumn, at: "key", "The source has no column \(name).") }
            // The larger types don't fit into a key.
            let isKey = column.kind == .integer && !["HUGEINT", "UBIGINT"].contains(column.type)
            guard try isKey && engine.query("SELECT count(*) = count(DISTINCT \(column.sql)) FROM \(sql)").columns[0].values == [.boolean(true)] else {
                throw PivotError(.contradiction, at: "key", "\(name) has to hold a different integer in every row.")
            }
            return column.sql
        }
        // DuckDB doesn't tell upper from lower case in names.
        let taken = Set(columns.keys.map { $0.lowercased() })
        let hidden = source.isParquet ? ["file_index", "file_row_number"] : ["rowid"]
        let missing = PivotError(.contradiction, at: "key", "The source has no row numbers. Name a column with a different integer in every row.")
        guard taken.isDisjoint(with: hidden) else { throw missing }
        guard source.isParquet else {
            do {
                try engine.query("SELECT rowid FROM \(sql) LIMIT 0")
            } catch ColumnarError.statementFailed(.invalidStatement, _) {
                throw missing
            }
            return "rowid"
        }
        // The rows are numbered across the files, in the order of the files.
        let files = try engine.query("SELECT CAST(file_index AS BIGINT), max(file_row_number) + 1 FROM \(sql) GROUP BY 1 ORDER BY 1")
        var offsets: [Int128] = [], total: Int128 = 0
        for case (.integer(let index), .integer(let count)) in zip(files.columns[0].values, files.columns[1].values) {
            // A file without rows isn't in the answer.
            while offsets.count <= index { offsets.append(total) }
            total += count
        }
        guard offsets.count > 1 else { return "file_row_number" }
        return "(CAST([\(offsets.map(String.init).joined(separator: ", "))] AS BIGINT[])[CAST(file_index AS BIGINT) + 1] + file_row_number)"
    }
}
#endif
