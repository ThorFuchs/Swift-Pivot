// SPDX-License-Identifier: Apache-2.0
#if Columnar
import Columnar
import JSON
import Pivot

/// A column with DuckDB's type and its counterpart in JSON.
struct Column: Sendable {
    enum Kind: Equatable, Sendable {
        case integer
        case decimal(scale: Int)
        case double, float
        case boolean
        /// Texts, and types that count as what DuckDB writes for them.
        case text
        case date
        /// A date with a time, in UTC if it is an instant.
        case timestamp(isInstant: Bool)
        /// Lists, structs, bytes and the like.
        case other
    }

    let name: String
    let type: String
    let kind: Kind
    /// Groups, compares and orders the values. Dates and times stay what they are.
    let sql: String

    init(name: String, type: String) {
        self.name = name
        self.type = type
        let column = quoted(name)
        switch type {
        case "TINYINT", "SMALLINT", "INTEGER", "BIGINT", "HUGEINT", "UTINYINT", "USMALLINT", "UINTEGER", "UBIGINT":
            (kind, sql) = (.integer, column)
        case "DOUBLE": (kind, sql) = (.double, column)
        case "FLOAT": (kind, sql) = (.float, column)
        case "BOOLEAN": (kind, sql) = (.boolean, column)
        case "DATE": (kind, sql) = (.date, column)
        case "TIMESTAMP", "TIMESTAMP_S", "TIMESTAMP_MS": (kind, sql) = (.timestamp(isInstant: false), column)
        case "TIMESTAMP WITH TIME ZONE":
            // A cast would use the time zone of the session, and epoch_us() turns infinity into NULL.
            (kind, sql) = (.timestamp(isInstant: true), """
                CASE WHEN \(column) IS NULL THEN NULL WHEN isfinite(\(column)) THEN make_timestamp(epoch_us(\(column))) \
                WHEN \(column) > TIMESTAMPTZ '2000-01-01 00:00:00+00' THEN TIMESTAMP 'infinity' ELSE TIMESTAMP '-infinity' END
                """)
        // A column can have a collation, for which 'a' and 'A' are the same.
        case "VARCHAR": (kind, sql) = (.text, "(\(column) COLLATE \"binary\")")
        case "TIMESTAMP_NS": (kind, sql) = (.text, "(replace(CAST(\(column) AS VARCHAR), ' ', 'T') COLLATE \"binary\")")
        case "UUID", "JSON", "TIME", "TIME WITH TIME ZONE":
            (kind, sql) = (.text, "(CAST(\(column) AS VARCHAR) COLLATE \"binary\")")
        case _ where type.hasPrefix("ENUM(") && type.hasSuffix(")"):
            (kind, sql) = (.text, "(CAST(\(column) AS VARCHAR) COLLATE \"binary\")")
        case _ where type.hasPrefix("DECIMAL(") && type.hasSuffix(")"):
            let scale = type.dropLast().split(separator: ",").last.flatMap { Int($0) }
            (kind, sql) = (scale.map { .decimal(scale: $0) } ?? .other, column)
        default: (kind, sql) = (.other, column)
        }
    }

    var isNumeric: Bool {
        switch kind {
        case .integer, .decimal, .double, .float: true
        default: false
        }
    }

    var isTemporal: Bool {
        switch kind {
        case .date, .timestamp: true
        default: false
        }
    }

    /// A value of ``sql`` as it leaves the database: a `FLOAT` as its shortest
    /// decimal, a date as text.
    func written(_ value: String) -> String {
        switch kind {
        case .float: "CAST(CAST(\(value) AS VARCHAR) AS DOUBLE)"
        case .date: "CAST(\(value) AS VARCHAR)"
        case .timestamp(false): "replace(CAST(\(value) AS VARCHAR), ' ', 'T')"
        // The texts sort by time: a plus sign comes before the point of a fraction, a Z would come after it.
        case .timestamp(true): "replace(CAST(\(value) AS VARCHAR), ' ', 'T') || '+00:00'"
        default: value
        }
    }

    /// Nil for a value without a counterpart: an infinite number, or a date before year 1.
    func json(_ value: ColumnarValue) -> JSON? {
        switch value {
        case .null: return .null
        case .boolean(let value): return .boolean(value)
        case .integer(let value): return .number(JSONNumber(integer: value))
        case .decimal(let value): return Self.json(value)
        // Minus zero is zero.
        case .double(let value): return (try? JSONNumber.fromFiniteDouble(value == 0 ? 0 : value)).map { .number($0) }
        case .text(let value): return isTemporal && value.contains("(BC)") ? nil : .string(value)
        case .bytes, .date, .timestamp: return nil
        }
    }

    /// 12.10 is 12.1, however many decimals the column has.
    private static func json(_ decimal: ColumnarDecimal) -> JSON? {
        var (units, scale) = (decimal.unscaled, decimal.scale)
        while scale > 0, units % 10 == 0 { (units, scale) = (units / 10, scale - 1) }
        return (try? JSONNumber(parsing: ColumnarDecimal(unscaled: units, scale: scale).description)).map { .number($0) }
    }
}

func quoted(_ name: String) -> String { "\"" + name.replacing("\"", with: "\"\"") + "\"" }
#endif
