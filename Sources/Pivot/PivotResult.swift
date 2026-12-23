// SPDX-License-Identifier: Apache-2.0
import JSON

/// The evaluated table. Every row names the source rows it came from.
public struct PivotResult: Hashable, Sendable {
    public struct Column: Hashable, Sendable {
        public enum Role: String, Hashable, Sendable {
            case dimension, measure
        }

        public var name: String
        public var role: Role
        public var unit: String?
        /// Whether adding the values over the rows means something. `nil`:
        /// it depends on the source column, and nobody has said.
        public var isAdditive: Bool?
        /// Whether a division didn't come out even and was rounded.
        public var isRounded: Bool
    }

    public struct Row: Hashable, Sendable {
        /// One entry per column. `nil` is no value, which is neither 0 nor `null`.
        public var values: [JSON?]
        /// Positions in ``PivotSource/rows``, ascending. Empty for a completed combination.
        public var sourceRows: [Int]
    }

    public var columns: [Column]
    public var rows: [Row]
    /// Source rows that `filter` removed.
    public var filteredRows: Int
    /// Source rows outside the declared bins, where the definition drops them.
    public var rowsOutsideBins: Int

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

/// How large an evaluation may get.
public struct PivotLimits: Hashable, Sendable {
    public var sourceRows: Int
    public var resultRows: Int

    public init(sourceRows: Int = 1_000_000, resultRows: Int = 1_000_000) {
        self.sourceRows = sourceRows
        self.resultRows = resultRows
    }
}
