// SPDX-License-Identifier: Apache-2.0
#if SQLite
import JSON
import Pivot
import SQLiteSwift

/// A column that the evaluation reads by value.
struct Dimension: Sendable {
    var column: String
    /// Usually the column itself. Where only a date's period matters, the
    /// part of the text that decides it, so that a day's times become one row.
    var sql: String
}

/// How the rows leave the database: one per combination of the dimensions,
/// or every single one.
struct Query: Sendable {
    var table: Table
    /// Nil if the conditions are tested in memory.
    var filter: Fragment?
    var dimensions: [Dimension]
    /// The positions of the measures that SQLite computes.
    var summarized: [Int]
    var isGrouped: Bool
    /// Keeps an integer and a `REAL` apart that SQLite finds equal and whose decimals differ.
    var separatesTypes = false

    var condition: String { filter.map { " WHERE \($0.sql)" } ?? "" }

    /// The expressions that tell gathered rows apart.
    var grouping: [String] {
        dimensions.flatMap { separatesTypes ? ["\($0.sql) COLLATE BINARY", "typeof(\($0.sql))"] : ["\($0.sql) COLLATE BINARY"] }
    }
}

/// The rows that left the database.
struct Gathered: Sendable {
    /// The smallest key behind every row, ascending.
    var firstKeys: [Int64] = []
    var values: [[SQLiteRawValue]] = []
    var known: GatheredRows
    var filteredRows = 0
    let columns: [String]

    var counts: [Int] { known.counts }

    func rows() throws -> [JSONObject] {
        try values.enumerated().map { index, values in
            try JSONObject(members: zip(columns, values).map { column, value in
                try JSONMember(column, value: json(value, column: column, row: index))
            })
        }
    }

    private func json(_ value: SQLiteRawValue, column: String, row: Int) throws -> JSON {
        guard let json = JSON(value) else {
            throw PivotError(.wrongType, at: "rows", row: row, "\(column) holds \(value), which isn't a JSON value.")
        }
        return json
    }
}

extension JSON {
    /// Nil for a BLOB, an infinite number and bytes that aren't UTF-8.
    init?(_ value: SQLiteRawValue) {
        switch value {
        case .null: self = .null
        case .integer(let integer): self = .number(JSONNumber(integer: integer))
        case .real(let double):
            guard let number = try? JSONNumber.fromFiniteDouble(double) else { return nil }
            self = .number(number)
        case .text(let bytes):
            guard let text = String(validating: bytes, as: UTF8.self) else { return nil }
            self = .string(text)
        case .blob: return nil
        }
    }
}

struct Reader {
    let definition: PivotDefinition
    let source: SQLitePivotSource
    let limits: PivotLimits
    let transaction: SQLiteTransaction

    typealias Answer = Result<(query: Query, gathered: Gathered), PivotError>

    func read() throws(SQLiteError) -> Answer {
        let table: Table
        switch try Table.read(source, in: transaction) {
        case .success(let found): table = found
        case .failure(let error): return .failure(error)
        }
        do {
            if let unknown = source.columns.first(where: { !table.columnNames.contains($0.name) }) {
                throw PivotError(.unknownColumn, at: "columns", "The source has no column \(unknown.name).")
            }
            try definition.check(source.columns, among: table.columnNames, limits: limits)
        } catch {
            return .failure(error as! PivotError)
        }

        // After unpivot the conditions apply to the rows it makes.
        var filter: Fragment?
        if definition.unpivot == nil, !definition.filter.isEmpty,
           let compiled = FilterCompiler(table: table).compile(definition.filter),
           try compiled.needsMemory.map({ (exception) throws(SQLiteError) in try exists(exception, in: table) }) != true {
            filter = compiled.passes
        }

        // Measures that SQLite turned out not to compute exactly for these values.
        var refused: Set<Int> = []
        var separatesTypes = false
        while true {
            let query = plan(table, filter: filter, refused: refused, separatesTypes: separatesTypes)
            let outcome: Outcome
            do throws(SQLiteError) {
                outcome = try gather(query)
            } catch {
                let sums = query.summarized.filter { definition.measures[$0].operation.adds }
                if error.details?.message == "integer overflow", !sums.isEmpty {
                    refused.formUnion(sums)
                    continue
                }
                guard error.code == .rowLimitExceeded else { throw error }
                let columns = query.dimensions.map(\.column).joined(separator: ", ")
                return .failure(PivotError(.limitExceeded, at: "rows", query.isGrouped
                    ? "More than \(limits.sourceRows) rows differ in \(columns) and would have to leave the database."
                    : "The definition needs every row, and there are more than \(limits.sourceRows)."))
            }
            switch outcome {
            case .refused(let measures): refused.formUnion(measures)
            case .mixedTypes: separatesTypes = true
            case .gathered(var gathered):
                if filter != nil, case .integer(let total)? = try transaction.scalar("SELECT count(*) FROM \(table.name)") {
                    gathered.filteredRows = Int(total) - gathered.counts.reduce(0, +)
                }
                return .success((query, gathered))
            }
        }
    }

    private func exists(_ condition: Fragment, in table: Table) throws(SQLiteError) -> Bool {
        try !transaction.queryRaw("SELECT 1 FROM \(table.name) WHERE \(condition.sql) LIMIT 1", condition.values).isEmpty
    }

    // MARK: Plan

    private func plan(_ table: Table, filter: Fragment?, refused: Set<Int>, separatesTypes: Bool) -> Query {
        let d = definition
        // Used as a value, or only for the period of a date (true if the hour matters).
        var byValue: Set<String> = [], periods: [String: Bool] = [:]
        if filter == nil { for condition in d.filter { condition.collectColumns(into: &byValue) } }
        if let unpivot = d.unpivot { byValue.formUnion(unpivot.columns.map(\.column)) }
        for derivation in d.derive {
            if case .datePart(let part) = derivation.operation {
                periods[derivation.column] = periods[derivation.column] == true || part == .hour
            } else {
                byValue.formUnion(derivation.inputs)
            }
        }
        byValue.formUnion(d.groupBy)
        byValue.formUnion(d.select)

        let isGrouped = d.select.isEmpty && d.unpivot == nil
        var summarized: [Int] = [], distinct: [Int] = []
        for (index, measure) in d.measures.enumerated() {
            for condition in measure.filter { condition.collectColumns(into: &byValue) }
            byValue.formUnion(measure.operation.order.map(\.column))
            guard let column = measure.column else { continue }
            if isGrouped, table.columnNames.contains(column), !refused.contains(index), measure.weight == nil, measure.filter.isEmpty {
                if [.count, .sum, .mean, .min, .max].contains(measure.operation) { summarized.append(index); continue }
                if measure.operation == .countDistinct { distinct.append(index); continue }
            }
            byValue.insert(column)
            if let weight = measure.weight { byValue.insert(weight) }
        }
        // Distinct values can't be put together from parts, so every row SQLite returns has to be a whole group.
        let mergesMembers = d.top.map { $0.others != nil || d.groupBy.count > 1 } ?? false
        if d.derive.isEmpty, !mergesMembers, !separatesTypes, byValue == Set(d.groupBy) {
            summarized = (summarized + distinct).sorted()
        } else {
            for index in distinct { byValue.insert(d.measures[index].column!) }
        }

        // Derived and unpivoted columns aren't in the table.
        let columns = byValue.union(periods.keys).intersection(table.columnNames).sorted()
        let dimensions = columns.map { column in
            let name = quoted(column)
            guard isGrouped, !byValue.contains(column), let needsHour = periods[column] else { return Dimension(column: column, sql: name) }
            // The 11th character parts the date from the time, and the 14th the hour from the minute.
            let separator = needsHour ? " AND substr(\(name), 14, 1) = ':'" : " AND length(\(name)) > 11"
            return Dimension(column: column, sql: """
                CASE WHEN typeof(\(name)) = 'text' AND substr(\(name), 11, 1) IN ('T', 't', ' ')\(separator) \
                THEN substr(\(name), 1, \(needsHour ? 13 : 10)) ELSE \(name) END
                """)
        }
        return Query(table: table, filter: filter, dimensions: dimensions, summarized: summarized, isGrouped: isGrouped,
                     separatesTypes: separatesTypes)
    }

    // MARK: Rows

    private enum Outcome {
        case gathered(Gathered)
        case refused([Int])
        case mixedTypes
    }

    /// A `REAL` below 10^9 with at most this many decimals has 15 digits or
    /// fewer. It is then the only `Double` nearest to that decimal, and adding
    /// up its millionths is exact.
    private static let decimals = 6

    private func summary(_ measure: PivotDefinition.Measure) -> [String] {
        let name = quoted(measure.column!)
        let count = "count(\(name))"
        let extremes = ["min(\(name) COLLATE BINARY)", "max(\(name) COLLATE BINARY)"]
        switch measure.operation {
        case .count: return [count]
        case .countDistinct: return [count] + extremes + ["count(DISTINCT \(name) COLLATE BINARY)"]
        case .min, .max: return [count] + extremes
        default:
            let units = "CAST(round(\(name) * 1e\(Self.decimals)) AS INTEGER)"
            let isExact = "abs(\(name)) < 1e9 AND \(units) / 1e\(Self.decimals) = \(name)"
            return [count,
                    "sum(CASE WHEN typeof(\(name)) = 'integer' THEN \(name) END)",
                    "sum(CASE WHEN typeof(\(name)) = 'real' AND abs(\(name)) < 1e9 THEN \(units) END)",
                    // What neither of the two adds up exactly.
                    "sum(CASE typeof(\(name)) WHEN 'integer' THEN 0 WHEN 'null' THEN 0 WHEN 'real' THEN NOT (\(isExact)) ELSE 1 END)"]
        }
    }

    private func gather(_ query: Query) throws(SQLiteError) -> Outcome {
        let measures = query.summarized.map { summary(definition.measures[$0]) }
        let key = query.table.key
        let columns = (query.isGrouped ? ["min(\(key))", "count(*)"] : [key, "1"])
            + query.dimensions.map(\.sql) + measures.flatMap(\.self)
        var sql = "SELECT \(columns.joined(separator: ", ")) FROM \(query.table.name)\(query.condition)"
        if query.isGrouped, !query.dimensions.isEmpty { sql += " GROUP BY \(query.grouping.joined(separator: ", "))" }
        let rows = try transaction.queryRaw(sql, query.filter?.values ?? [], limits: SQLiteQueryLimits(
            maxRows: limits.sourceRows, maxBytes: transaction.limits.hardMaxResultBytes))

        var gathered = Gathered(known: GatheredRows(columnNames: query.table.columnNames), columns: query.dimensions.map(\.column))
        for index in query.summarized { gathered.known.summaries[index] = [] }
        var refused: Set<Int> = []
        // Without dimensions there is one row even for an empty table.
        let found = rows.compactMap { row in row[0].integer.map { (key: $0, values: row.values) } }.sorted { $0.key < $1.key }
        let first = 2 + query.dimensions.count
        for (key, row) in found {
            gathered.firstKeys.append(key)
            gathered.known.counts.append(Int(row[1].integer!))
            let values = Array(row[2..<first])
            if query.isGrouped, !query.separatesTypes,
               zip(query.dimensions, values).contains(where: { $1.isImprecise && !query.table.holdsOnlyIntegers($0.column) }) { return .mixedTypes }
            gathered.values.append(values)
            var position = first
            for (index, expressions) in zip(query.summarized, measures) {
                let parts = row[position..<(position + expressions.count)]
                position += expressions.count
                if let summary = read(Array(parts), of: definition.measures[index], in: query.table) {
                    gathered.known.summaries[index]!.append(summary)
                } else {
                    refused.insert(index)
                }
            }
        }
        return refused.isEmpty ? .gathered(gathered) : .refused(Array(refused))
    }

    /// Nil if SQLite's answer isn't Pivot's for these values.
    private func read(_ parts: [SQLiteRawValue], of measure: PivotDefinition.Measure, in table: Table) -> GatheredRows.Summary? {
        var summary = GatheredRows.Summary(count: Int(parts[0].integer!))
        switch measure.operation {
        case .count: break
        case .countDistinct, .min, .max:
            let (least, greatest) = (parts[1], parts[2])
            guard least.kind != .null else { break }
            // Numbers sort before texts and texts before BLOBs, so the ends show whether the values are of one kind.
            let areNumbers = [least, greatest].allSatisfy { [.integer, .real].contains($0.kind) }
            let areTexts = least.kind == .text && greatest.kind == .text
            let isPrecise = table.holdsOnlyIntegers(measure.column!) || !(least.isImprecise || greatest.isImprecise)
            // The order of texts is Pivot's only in UTF-8, for equality it doesn't matter.
            guard isPrecise, areNumbers || (areTexts && (table.isUTF8 || measure.operation == .countDistinct)) else { return nil }
            if measure.operation == .countDistinct {
                summary.distinct = Int(parts[3].integer!)
            } else {
                guard let least = JSON(least), let greatest = JSON(greatest) else { return nil }
                summary.least = least
                summary.greatest = greatest
            }
        default:
            guard parts[3].integer ?? 0 == 0 else { return nil }
            summary.sum = [(Int(parts[1].integer ?? 0), 0), (Int(parts[2].integer ?? 0), -Self.decimals)]
        }
        return summary
    }
}

extension SQLiteRawValue {
    var integer: Int64? { if case .integer(let value) = self { value } else { nil } }

    /// Whether an integer and a `REAL` of this size can be equal in SQLite and differ as decimals.
    var isImprecise: Bool {
        switch self {
        case .integer(let value): value.magnitude >= firstInexactInteger
        case .real(let value): value.magnitude >= Double(firstInexactInteger)
        default: false
        }
    }
}

extension PivotDefinition.Measure.Operation {
    var adds: Bool { self == .sum || self == .mean }
}

extension PivotDefinition.Condition {
    func collectColumns(into columns: inout Set<String>) {
        switch self {
        case .column(let column, _): columns.insert(column)
        case .not(let inner): inner.collectColumns(into: &columns)
        case .any(let list), .all(let list): for inner in list { inner.collectColumns(into: &columns) }
        }
    }
}
#endif
