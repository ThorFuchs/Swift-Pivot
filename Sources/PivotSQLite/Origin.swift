// SPDX-License-Identifier: Apache-2.0
#if SQLite
import SQLiteSwift

extension SQLitePivotResult.Origin {
    /// More combinations than this are matched here rather than listed in a query.
    private static let listed = 200
    private static let pageSize = 20_000

    func keys(of positions: [Int], in transaction: SQLiteTransaction) throws(SQLiteError) -> [Int64] {
        let bytes = transaction.limits.hardMaxResultBytes
        let table = query.table
        let matches: [Fragment] = positions.count > Self.listed || query.dimensions.isEmpty ? [] : positions.map { position in
            .joined(zip(query.dimensions, gathered.values[position]).flatMap { dimension, value in
                let equal = Fragment(sql: "\(dimension.sql) COLLATE BINARY IS ?", values: [value])
                return query.separatesTypes ? [equal, Fragment(sql: "typeof(\(dimension.sql)) = '\(value.kind.rawValue)'")] : [equal]
            }, by: " AND ")
        }
        if !matches.isEmpty || query.dimensions.isEmpty {
            var parts = [query.filter].compactMap { $0 }
            if !matches.isEmpty { parts.append(Fragment(sql: "(\(Fragment.joined(matches, by: " OR ").sql))", values: matches.flatMap(\.values))) }
            let condition = parts.isEmpty ? Fragment(sql: "1") : Fragment.joined(parts, by: " AND ")
            return try transaction.queryRaw("SELECT \(table.key) FROM \(table.name) WHERE \(condition.sql) ORDER BY 1", condition.values,
                                            limits: SQLiteQueryLimits(maxRows: limits.sourceRows, maxBytes: bytes)).compactMap { $0[0].integer }
        }

        let wanted = Set(positions.map { gathered.values[$0].map(normalized) })
        let columns = ([table.key] + query.dimensions.map(\.sql)).joined(separator: ", ")
        let filter = query.filter.map { "\($0.sql) AND " } ?? ""
        var keys: [Int64] = []
        var last: Int64?
        while true {
            let page = try transaction.queryRaw(
                "SELECT \(columns) FROM \(table.name) WHERE \(filter)\(last == nil ? "1" : "\(table.key) > ?") ORDER BY \(table.key) LIMIT \(Self.pageSize)",
                (query.filter?.values ?? []) + (last.map { [.integer($0)] } ?? []),
                limits: SQLiteQueryLimits(maxRows: Self.pageSize, maxBytes: bytes))
            for row in page where wanted.contains(row.values.dropFirst().map(normalized)) { keys.append(row[0].integer!) }
            guard page.count == Self.pageSize else { return keys }
            last = page.last![0].integer
        }
    }

    /// SQLite puts 1 and 1.0 into one group.
    private func normalized(_ value: SQLiteRawValue) -> SQLiteRawValue {
        guard !query.separatesTypes, case .real(let double) = value, let integer = Int64(exactly: double) else { return value }
        return .integer(integer)
    }
}
#endif
