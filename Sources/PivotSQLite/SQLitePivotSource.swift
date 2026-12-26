// SPDX-License-Identifier: Apache-2.0
#if SQLite
import JSON
import Pivot
import SQLiteSwift

/// A table or view of a SQLite database to evaluate a definition on.
///
/// `NULL` becomes `null`, a `REAL` the shortest decimal that names it, as in
/// JSON: 0.1 is one tenth. A `BLOB` has no counterpart and is refused where
/// its value is needed.
public struct SQLitePivotSource: Hashable, Sendable {
    /// The table or view, in the database's main schema.
    public var table: String
    /// Facts about columns that the table can't show.
    public var columns: [PivotSource.Column]
    /// The column that identifies a row and gives the rows their order: a
    /// unique integer. `nil` is the table's rowid. A view, a virtual table
    /// or a table `WITHOUT ROWID` needs one.
    public var key: String?

    /// Names a table or view. Nothing is read before an evaluation.
    public init(table: String, columns: [PivotSource.Column] = [], key: String? = nil) {
        self.table = table
        self.columns = columns
        self.key = key
    }
}

/// An evaluated table, with the way back to the rows of the database.
public struct SQLitePivotResult: Sendable {
    /// The same table that an evaluation in memory gives. Its rows don't name
    /// their source rows, `sourceRows` is empty: ask ``keys(ofRow:in:)``.
    public let table: PivotResult
    /// How many rows left the database. Far fewer than it has rows means that SQLite did the work.
    public let rowsRead: Int

    let origin: Origin

    /// The keys of the source rows behind a row of the result, ascending.
    /// Empty for a completed combination.
    ///
    /// They are looked up now. If the table has changed since the
    /// evaluation, they are the rows that belong there today.
    public func keys(ofRow row: Int, in database: SQLiteDatabase) async throws -> [Int64] {
        let gathered = origin.rows[row]
        // A row that stands for itself needs no query.
        if gathered.allSatisfy({ origin.gathered.counts[$0] == 1 }) { return gathered.map { origin.gathered.firstKeys[$0] }.sorted() }
        let origin = origin
        return try await database.read { transaction throws(SQLiteError) in try origin.keys(of: gathered, in: transaction) }
    }

    struct Origin: Sendable {
        let query: Query
        let gathered: Gathered
        /// The gathered rows behind every row of the result.
        let rows: [[Int]]
        let limits: PivotLimits
    }
}

extension PivotDefinition {
    /// Evaluates the definition on a table of a SQLite database.
    ///
    /// The result equals the one of `evaluate(_:limits:)` with the same
    /// rows, digit for digit. SQLite filters, groups, counts and adds up
    /// where that is exact; everything else runs in memory on what is left.
    /// Everything is read from one snapshot.
    ///
    /// `limits.sourceRows` bounds the rows that leave the database, not those
    /// of the table. The database's own limits hold as well.
    ///
    /// - Throws: `PivotError`, whose `row` is the key of the source row here, or `SQLiteError`.
    public func evaluate(_ source: SQLitePivotSource, in database: SQLiteDatabase,
                         limits: PivotLimits = PivotLimits()) async throws -> SQLitePivotResult {
        let definition = self
        let (query, gathered) = try await database.read { transaction throws(SQLiteError) in
            try Reader(definition: definition, source: source, limits: limits, transaction: transaction).read()
        }.get()

        // The conditions that SQLite has already applied.
        var rest = definition
        if query.filter != nil { rest.filter = [] }
        do {
            let rows = PivotSource(columns: source.columns, rows: try gathered.rows())
            var table = try rest.evaluate(rows, gathered: gathered.known, limits: limits)
            let origins = table.rows.map(\.sourceRows)
            for index in table.rows.indices { table.rows[index].sourceRows = [] }
            table.filteredRows += gathered.filteredRows
            return SQLitePivotResult(table: table, rowsRead: gathered.counts.count,
                                     origin: .init(query: query, gathered: gathered, rows: origins, limits: limits))
        } catch var error as PivotError {
            error.row = error.row.map { Int(gathered.firstKeys[$0]) }
            throw error
        }
    }
}
#endif
