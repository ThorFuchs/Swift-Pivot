// SPDX-License-Identifier: Apache-2.0
#if Columnar
import Columnar
import JSON
import Pivot

/// Parquet files or a table of a Swift-Columnar engine to evaluate a definition on.
///
/// `NULL` becomes `null`, a `DOUBLE` or `FLOAT` the shortest decimal that
/// names it, as in JSON: 0.1 is one tenth. Dates and times become texts that
/// sort by time, `2026-01-31`, `2026-01-31T09:30:00` and, for an instant,
/// `2026-01-31T09:30:00+00:00`. Lists, structs and bytes have no counterpart
/// and are refused where their values are needed.
public struct ColumnarPivotSource: Hashable, Sendable {
    /// Facts about columns that the files or the table can't show.
    public var columns: [PivotSource.Column]
    /// The column that identifies a row and gives the rows their order: a
    /// different integer in every row. `nil` is the position of a row in the
    /// Parquet files, from 0 and across all of them, or the rowid of a table.
    /// A view needs a column.
    public var key: String?

    /// Stands after `FROM`.
    let sql: String
    let isParquet: Bool

    /// Names Parquet files, whose rows follow each other in the order of the files. Nothing is read before an evaluation.
    ///
    /// The files have to be in a folder of the engine.
    public init(parquet paths: [String], columns: [PivotSource.Column] = [], key: String? = nil) {
        let list = paths.map { "'" + $0.replacing("'", with: "''") + "'" }.joined(separator: ", ")
        // Without the option a folder such as `region=eu` in a path would add a column.
        self.init(sql: "read_parquet([\(list)], hive_partitioning = false)", isParquet: true, columns: columns, key: key)
    }

    /// Names a revision of a dataset. Nothing is read before an evaluation.
    public init(_ revision: ColumnarRevision, columns: [PivotSource.Column] = [], key: String? = nil) {
        self.init(sql: revision.sql, isParquet: true, columns: columns, key: key)
    }

    /// Names a table or view of the engine. Nothing is read before an evaluation.
    public init(table: String, columns: [PivotSource.Column] = [], key: String? = nil) {
        self.init(sql: quoted(table), isParquet: false, columns: columns, key: key)
    }

    private init(sql: String, isParquet: Bool, columns: [PivotSource.Column], key: String?) {
        self.sql = sql
        self.isParquet = isParquet
        self.columns = columns
        self.key = key
    }
}

/// An evaluated table, with the way back to the rows of the files or the table.
public struct ColumnarPivotResult: Sendable {
    /// The same table that an evaluation in memory gives. Its rows don't name
    /// their source rows, `sourceRows` is empty: ask ``keys(ofRow:in:)``.
    public let table: PivotResult
    /// How many rows left the database. Far fewer than it has rows means that DuckDB did the work.
    public let rowsRead: Int

    let query: Query
    let gathered: Gathered
    /// The gathered rows behind every row of the result.
    let origins: [[Int]]
    let limits: PivotLimits

    /// The keys of the source rows behind a row of the result, ascending.
    /// Empty for a completed combination.
    ///
    /// They are looked up now, so the source has to be the same as at the
    /// evaluation. `limits.sourceRows` bounds them too: beyond it, this throws
    /// `ColumnarError.tooManyRows`.
    public func keys(ofRow row: Int, in engine: ColumnarEngine) async throws -> [Int64] {
        let positions = origins[row]
        // A row that stands for itself needs no query.
        if positions.allSatisfy({ gathered.counts[$0] == 1 }) { return positions.map { gathered.firstKeys[$0] }.sorted() }
        return try await keys(of: positions, in: engine)
    }

    private func keys(of positions: [Int], in engine: isolated ColumnarEngine) throws -> [Int64] {
        let table = query.table
        let dimensions = query.dimensions.map { ", \($0.sql)" }.joined()
        let names = query.dimensions.indices.map { "w\($0)" }
        var sql = "SELECT k FROM (SELECT \(table.key)\(dimensions) FROM \(table.sql)\(query.condition)) AS found(\((["k"] + names).joined(separator: ", ")))"
        if !names.isEmpty {
            // The rows with the same values as the first one of each gathered row.
            let firstKeys = positions.map { String(gathered.firstKeys[$0]) }.joined(separator: ", ")
            sql += """
                 SEMI JOIN (SELECT DISTINCT \(query.dimensions.map(\.sql).joined(separator: ", ")) FROM \(table.sql) \
                WHERE \(table.key) IN (\(firstKeys))) AS wanted(\(names.joined(separator: ", "))) \
                ON \(names.map { "found.\($0) IS NOT DISTINCT FROM wanted.\($0)" }.joined(separator: " AND "))
                """
        }
        let result = try engine.query("\(sql) ORDER BY k", query.filter?.values ?? [], maximumRows: limits.sourceRows)
        return result.columns[0].values.compactMap { $0.integer.map { Int64($0) } }
    }
}

extension PivotDefinition {
    /// Evaluates the definition on Parquet files or a table of a Swift-Columnar engine.
    ///
    /// The result equals the one of `evaluate(_:limits:)` with the same
    /// rows, digit for digit. DuckDB filters, groups, counts and adds up
    /// where that is exact; everything else runs in memory on what is left.
    /// It takes several statements, so no other engine should change the table meanwhile.
    ///
    /// `limits.sourceRows` bounds the rows that leave the database, not those
    /// of the source.
    ///
    /// - Throws: `PivotError`, whose `row` is the key of the source row here, or `ColumnarError`.
    public func evaluate(_ source: ColumnarPivotSource, in engine: ColumnarEngine,
                         limits: PivotLimits = PivotLimits()) async throws -> ColumnarPivotResult {
        let (query, gathered) = try await Reader(definition: self, source: source, limits: limits).read(in: engine)

        // The conditions that DuckDB has already applied.
        var rest = self
        if query.filter != nil { rest.filter = [] }
        do {
            let rows = PivotSource(columns: source.columns, rows: try gathered.rows())
            var table = try rest.evaluate(rows, gathered: gathered.known, limits: limits)
            let origins = table.rows.map(\.sourceRows)
            for index in table.rows.indices { table.rows[index].sourceRows = [] }
            table.filteredRows += gathered.filteredRows
            return ColumnarPivotResult(table: table, rowsRead: gathered.counts.count, query: query, gathered: gathered,
                                       origins: origins, limits: limits)
        } catch var error as PivotError {
            error.row = error.row.map { Int(gathered.firstKeys[$0]) }
            throw error
        }
    }
}
#endif
