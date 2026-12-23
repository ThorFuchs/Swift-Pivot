// SPDX-License-Identifier: Apache-2.0
import JSON

/// The rows to evaluate, with what is known about their columns.
public struct PivotSource: Sendable {
    /// Facts about a column that its values can't show.
    public struct Column: Hashable, Sendable {
        public var name: String
        public var unit: String?
        /// Whether the values add up, such as amounts or counts. Ratios and
        /// averages are `false`. `nil` means nobody has said.
        public var isAdditive: Bool?

        public init(_ name: String, unit: String? = nil, isAdditive: Bool? = nil) {
            self.name = name
            self.unit = unit
            self.isAdditive = isAdditive
        }
    }

    /// The declared columns. Columns that only appear in the rows can be used too.
    public var columns: [Column]
    public var rows: [JSONObject]

    public init(columns: [Column] = [], rows: [JSONObject]) {
        self.columns = columns
        self.rows = rows
    }

    /// Reads a JSON array with one object per row.
    public init(columns: [Column] = [], json: JSON) throws {
        guard let items = json.arrayValue else {
            throw PivotError(.wrongType, at: "rows", "The source has to be an array of objects.")
        }
        self.columns = columns
        rows = try items.enumerated().map { index, item in
            guard let object = item.objectValue else {
                throw PivotError(.wrongType, at: "rows", row: index, "Every row has to be an object.")
            }
            return object
        }
    }
}
