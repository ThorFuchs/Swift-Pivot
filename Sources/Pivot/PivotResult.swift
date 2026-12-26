// SPDX-License-Identifier: Apache-2.0
import JSON

/// The evaluated table. Every row names the source rows it came from.
public struct PivotResult: Hashable, Sendable {
    /// A column of the result and what is known about it.
    public struct Column: Hashable, Sendable {
        /// Whether a column names a row or measures it.
        public enum Role: String, Hashable, Sendable {
            /// A dimension tells rows apart, a measure is a value to show.
            case dimension, measure
        }

        /// The name that ``Row/values`` uses.
        public var name: String
        /// What the column is for.
        public var role: Role
        /// The unit of its numbers, taken over from the source where it still holds.
        public var unit: String?
        /// Whether adding the values over the rows means something. `nil`:
        /// it depends on the source column, and nobody has said.
        public var isAdditive: Bool?
        /// Whether a division didn't come out even and was rounded.
        public var isRounded: Bool

        package init(name: String, role: Role, unit: String?, isAdditive: Bool?, isRounded: Bool) {
            self.name = name
            self.role = role
            self.unit = unit
            self.isAdditive = isAdditive
            self.isRounded = isRounded
        }
    }

    /// A row of the result.
    public struct Row: Hashable, Sendable {
        /// One entry per column. `nil` is no value, which is neither 0 nor `null`.
        public var values: [JSON?]
        /// Positions in ``PivotSource/rows``, ascending. Empty for a completed combination.
        public var sourceRows: [Int]

        package init(values: [JSON?], sourceRows: [Int]) {
            self.values = values
            self.sourceRows = sourceRows
        }
    }

    /// The columns in their order.
    public var columns: [Column]
    /// The rows in their order.
    public var rows: [Row]
    /// Rows that `filter` removed. After `unpivot`, one source row is several.
    public var filteredRows: Int
    /// Rows outside the declared bins, where the definition drops them.
    public var rowsOutsideBins: Int

    package init(columns: [Column], rows: [Row], filteredRows: Int, rowsOutsideBins: Int) {
        self.columns = columns
        self.rows = rows
        self.filteredRows = filteredRows
        self.rowsOutsideBins = rowsOutsideBins
    }

    /// The value in a row, or `nil` where there is none.
    public subscript(row: Int, column: String) -> JSON? {
        columns.firstIndex { $0.name == column }.flatMap { rows[row].values[$0] }
    }

    /// One JSON object per row, without the members that have no value.
    public func objects() throws -> [JSONObject] {
        try rows.map { row in
            try JSONObject(members: zip(columns, row.values).compactMap { column, value in
                value.map { JSONMember(column.name, value: $0) }
            })
        }
    }
}

extension PivotSource {
    /// An evaluated table as the input of another evaluation. What is known
    /// about its columns stays known. Its rows are the source rows of what
    /// comes next; ``PivotResult/tracing(through:)`` leads back further.
    public init(_ result: PivotResult) throws {
        try self.init(columns: result.columns.map { Column($0.name, unit: $0.unit, isAdditive: $0.isAdditive) },
                      rows: result.objects())
    }
}

extension PivotResult {
    /// The same table with the source rows of `earlier`, which it was computed from.
    public func tracing(through earlier: PivotResult) -> PivotResult {
        var traced = self
        for index in traced.rows.indices {
            traced.rows[index].sourceRows = Set(rows[index].sourceRows.flatMap { earlier.rows[$0].sourceRows }).sorted()
        }
        return traced
    }
}

/// How large an evaluation may get.
public struct PivotLimits: Hashable, Sendable {
    /// Before and after `unpivot`.
    public var sourceRows: Int
    /// Also bounds the cells of a pivoted table.
    public var resultRows: Int

    /// Creates limits, by default a million rows each.
    public init(sourceRows: Int = 1_000_000, resultRows: Int = 1_000_000) {
        self.sourceRows = sourceRows
        self.resultRows = resultRows
    }
}
