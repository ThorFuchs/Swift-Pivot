// SPDX-License-Identifier: Apache-2.0
#if Columnar
import Columnar
import JSON
import Pivot

/// A column that the evaluation reads by value.
struct Dimension: Sendable {
    let column: Column
    /// Usually the column itself. Where only a date's period matters, what
    /// decides it, so that a day's times become one row.
    let sql: String
    /// How a value of ``sql`` leaves the database.
    let written: String

    init(_ column: Column, position: Int) {
        self.column = column
        sql = column.sql
        written = column.written("d\(position)")
    }

    /// Reads no more of the column's dates than their day, or their hour.
    init(_ column: Column, position: Int, needsHour: Bool) {
        self.column = column
        switch column.kind {
        case .timestamp where needsHour:
            sql = "date_trunc('hour', \(column.sql))"
            written = column.written("d\(position)")
        case .timestamp:
            sql = "CAST(\(column.sql) AS DATE)"
            written = "CAST(d\(position) AS VARCHAR)"
        case .text:
            // The 11th character parts the date from the time, and the 14th the hour from the minute.
            let text = column.sql, separator = needsHour ? " AND substr(\(text), 14, 1) = ':'" : " AND length(\(text)) > 11"
            sql = """
                CASE WHEN substr(\(text), 11, 1) IN ('T', 't', ' ')\(separator) \
                THEN substr(\(text), 1, \(needsHour ? 13 : 10)) ELSE \(text) END
                """
            written = "d\(position)"
        default:
            sql = column.sql
            written = column.written("d\(position)")
        }
    }
}

/// How the rows leave the database: one per combination of the dimensions,
/// or every single one.
struct Query: Sendable {
    let table: Table
    /// Nil if the conditions are tested in memory.
    let filter: Fragment?
    let dimensions: [Dimension]
    /// The positions of the measures that DuckDB computes.
    let summarized: [Int]
    let isGrouped: Bool

    var condition: String { filter.map { " WHERE \($0.sql)" } ?? "" }
}

/// The rows that left the database.
struct Gathered: Sendable {
    /// The smallest key behind every row, ascending.
    var firstKeys: [Int64] = []
    var values: [[ColumnarValue]] = []
    var known: GatheredRows
    var filteredRows = 0
    let columns: [Column]

    var counts: [Int] { known.counts }

    func rows() throws -> [JSONObject] {
        try values.enumerated().map { index, values in
            try JSONObject(members: zip(columns, values).map { column, value in
                guard let json = column.json(value) else {
                    throw PivotError(.wrongType, at: "rows", row: index, "\(column.name) holds \(value), which isn't a JSON value.")
                }
                return JSONMember(column.name, value: json)
            })
        }
    }
}

/// Reads the source for a definition. Every call runs on the engine without a pause, so that no other statement of the
/// same engine comes between two of its own.
struct Reader {
    let definition: PivotDefinition
    let source: ColumnarPivotSource
    let limits: PivotLimits

    func read(in engine: isolated ColumnarEngine) throws -> (query: Query, gathered: Gathered) {
        let table = try Table.read(source, in: engine)
        if let unknown = source.columns.first(where: { table.columns[$0.name] == nil }) {
            throw PivotError(.unknownColumn, at: "columns", "The source has no column \(unknown.name).")
        }
        try definition.check(source.columns, among: table.columnNames, limits: limits)

        // After unpivot the conditions apply to the rows it makes.
        var filter: Fragment?
        if definition.unpivot == nil, !definition.filter.isEmpty, let compiled = FilterCompiler(table: table).compile(definition.filter) {
            if let exception = compiled.needsMemory, let key = try firstKey(where: exception, in: table, engine) {
                try reportMistake(in: key, of: table, engine)
            } else {
                filter = compiled.passes
            }
        }

        // Measures that DuckDB can't compute, or turned out not to compute exactly for these values.
        var refused = Set(definition.measures.indices.filter { index in
            guard let column = definition.measures[index].column.flatMap({ table.columns[$0] }) else { return false }
            return !Self.canSummarize(definition.measures[index].operation, column)
        })
        while true {
            let query = try plan(table, filter: filter, refused: refused)
            do {
                let outcome = try gather(query, in: engine)
                guard outcome.inexact.isEmpty else {
                    refused.formUnion(outcome.inexact)
                    continue
                }
                var gathered = outcome.gathered
                if filter != nil, case .integer(let total)? = try engine.query("SELECT count(*) FROM \(table.sql)").columns[0].values.first {
                    gathered.filteredRows = Int(total) - gathered.counts.reduce(0, +)
                }
                return (query, gathered)
            } catch ColumnarError.statementFailed(.value, let message) {
                // A sum beyond 128 bits.
                let sums = query.summarized.filter { definition.measures[$0].operation.adds }
                guard !sums.isEmpty else { throw ColumnarError.statementFailed(.value, message: message) }
                refused.formUnion(sums)
            } catch ColumnarError.tooManyRows {
                let columns = query.dimensions.map(\.column.name).joined(separator: ", ")
                throw PivotError(.limitExceeded, at: "rows", query.isGrouped
                    ? "More than \(limits.sourceRows) rows differ in \(columns) and would have to leave the database."
                    : "The definition needs every row, and there are more than \(limits.sourceRows).")
            }
        }
    }

    private func firstKey(where condition: Fragment, in table: Table, _ engine: isolated ColumnarEngine) throws -> Int64? {
        let found = try engine.query("SELECT min(\(table.key)) FROM \(table.sql) WHERE \(condition.sql)", condition.values)
        guard case .integer(let key)? = found.columns[0].values.first else { return nil }
        return Int64(key)
    }

    /// Throws what the conditions say about a row that DuckDB can't test. Memory would find it too, but would need
    /// every row for that.
    private func reportMistake(in key: Int64, of table: Table, _ engine: isolated ColumnarEngine) throws {
        var names: Set<String> = []
        for condition in definition.filter { condition.collectColumns(into: &names) }
        // A column without JSON values can only be the mistake itself. Then the plan refuses it.
        let columns = names.sorted().compactMap { table.columns[$0] }.filter { $0.kind != .other }
        let values = columns.map { $0.written($0.sql) }.joined(separator: ", ")
        let row = try engine.query("SELECT \(values) FROM \(table.sql) WHERE \(table.key) = \(key)", maximumRows: 1)
        let gathered = Gathered(firstKeys: [key], values: [row.columns.map { $0.values[0] }],
                                known: GatheredRows(columnNames: names, counts: [1]), columns: columns)
        do {
            _ = try PivotDefinition(filter: definition.filter, select: Array(names.sorted().prefix(1)))
                .evaluate(PivotSource(rows: gathered.rows()), gathered: gathered.known, limits: limits)
        } catch var error as PivotError {
            error.row = error.row.map { _ in Int(key) }
            throw error
        }
    }

    // MARK: Plan

    private static func canSummarize(_ operation: PivotDefinition.Measure.Operation, _ column: Column) -> Bool {
        switch operation {
        case .count: true
        case .countDistinct: column.kind != .other
        case .min, .max: column.kind != .other && column.kind != .boolean
        default: column.isNumeric
        }
    }

    private func refuseOthers(_ columns: [Column]) throws {
        guard let other = columns.first(where: { $0.kind == .other }) else { return }
        throw PivotError(.wrongType, at: "rows", "\(other.name) has the type \(other.type), whose values aren't JSON values.")
    }

    private func plan(_ table: Table, filter: Fragment?, refused: Set<Int>) throws -> Query {
        let plan = GatheringPlan(definition, columnNames: table.columnNames, testsConditions: filter == nil, refused: refused)
        let columns = plan.columns.map { table.columns[$0]! }
        try refuseOthers(columns)
        let dimensions = columns.enumerated().map { position, column in
            plan.period(of: column.name).map { Dimension(column, position: position, needsHour: $0) } ?? Dimension(column, position: position)
        }
        return Query(table: table, filter: filter, dimensions: dimensions, summarized: plan.summarized, isGrouped: plan.isGrouped)
    }

    // MARK: Rows

    /// A `DOUBLE` below 10^9 with at most this many decimals has 15 digits or
    /// fewer. It is then the only `Double` nearest to that decimal, and adding
    /// up its millionths is exact.
    private static let decimals = 6

    /// Something that DuckDB computes for a measure. A value of the column leaves the database as one.
    private struct Part {
        let sql: String
        var column: Column?

        func written(_ value: String) -> String { column?.written(value) ?? value }
    }

    private func summary(_ measure: PivotDefinition.Measure, _ column: Column) -> [Part] {
        let value = column.sql, count = Part(sql: "count(\(value))")
        let extremes = ["min", "max"].map { Part(sql: "\($0)(\(value))", column: column) }
        switch (measure.operation, column.kind) {
        case (.count, _): return [Part(sql: "count(\(quoted(column.name)))")]
        case (.countDistinct, _): return [count] + extremes + [Part(sql: "count(DISTINCT \(value))")]
        case (.min, _), (.max, _): return [count] + extremes
        case (_, .integer), (_, .decimal): return [count, Part(sql: "sum(\(value))")]
        default:
            let number = column.kind == .float ? column.written(value) : value
            let units = "TRY_CAST(round(\(number) * 1e\(Self.decimals)) AS BIGINT)"
            return [count,
                    Part(sql: "sum(\(units)) FILTER (WHERE abs(\(number)) < 1e9)"),
                    // What that doesn't add up exactly.
                    Part(sql: "count(*) FILTER (WHERE \(value) IS NOT NULL AND (abs(\(number)) < 1e9 AND \(units) / 1e\(Self.decimals) = \(number)) IS NOT TRUE)")]
        }
    }

    /// Returns the rows and the measures that aren't exact in them.
    private func gather(_ query: Query, in engine: isolated ColumnarEngine) throws -> (gathered: Gathered, inexact: Set<Int>) {
        let table = query.table
        let columns = query.summarized.map { table.columns[definition.measures[$0].column!]! }
        let measures = zip(query.summarized, columns).map { summary(definition.measures[$0], $1) }
        let parts = measures.flatMap(\.self)

        // The inner names are the ones of the outer query only, where no column of the table can have the same.
        let inner = (query.isGrouped ? ["min(\(table.key))", "count(*)"] : [table.key, "1"]) + query.dimensions.map(\.sql) + parts.map(\.sql)
        let names = ["k", "c"] + query.dimensions.indices.map { "d\($0)" } + parts.indices.map { "m\($0)" }
        let outer = ["k", "c"] + query.dimensions.map(\.written) + parts.enumerated().map { $1.written("m\($0)") }
        let sql = """
            SELECT \(outer.joined(separator: ", ")) FROM (SELECT \(inner.joined(separator: ", ")) FROM \(table.sql)\(query.condition)\
            \(query.isGrouped ? " GROUP BY ALL" : "")) AS gathered(\(names.joined(separator: ", "))) WHERE k IS NOT NULL ORDER BY k
            """
        let result = try engine.query(sql, query.filter?.values ?? [], maximumRows: limits.sourceRows)

        var gathered = Gathered(known: GatheredRows(columnNames: table.columnNames), columns: query.dimensions.map(\.column))
        for index in query.summarized { gathered.known.summaries[index] = [] }
        var inexact: Set<Int> = []
        let first = 2 + query.dimensions.count
        for row in 0..<result.rowCount {
            gathered.firstKeys.append(Int64(result.columns[0].values[row].integer!))
            gathered.known.counts.append(Int(result.columns[1].values[row].integer!))
            gathered.values.append(result.columns[2..<first].map { $0.values[row] })
            var position = first
            for ((index, column), expressions) in zip(zip(query.summarized, columns), measures) {
                let values = result.columns[position..<(position + expressions.count)].map { $0.values[row] }
                position += expressions.count
                if let summary = read(values, of: definition.measures[index].operation, column) {
                    gathered.known.summaries[index]!.append(summary)
                } else {
                    inexact.insert(index)
                }
            }
        }
        return (gathered, inexact)
    }

    /// Nil if DuckDB's answer isn't Pivot's for these values.
    private func read(_ values: [ColumnarValue], of operation: PivotDefinition.Measure.Operation, _ column: Column) -> GatheredRows.Summary? {
        var summary = GatheredRows.Summary(count: Int(values[0].integer!))
        guard operation != .count, summary.count > 0 else {
            if operation == .countDistinct { summary.distinct = 0 }
            return summary
        }
        switch operation {
        case .countDistinct, .min, .max:
            // Infinity and NaN are at the ends.
            guard let least = column.json(values[1]), let greatest = column.json(values[2]) else { return nil }
            if operation == .countDistinct {
                summary.distinct = Int(values[3].integer!)
            } else {
                // Only years of four digits sort like their texts.
                if column.isTemporal, ![least, greatest].allSatisfy({ $0.stringValue.map { CalendarDate(String($0.prefix(10))) != nil } ?? false }) { return nil }
                summary.least = least
                summary.greatest = greatest
            }
        default:
            switch values[1] {
            case .decimal(let sum): summary.sum = [(sum.unscaled, -sum.scale)]
            case .integer(let sum) where column.kind == .integer: summary.sum = [(sum, 0)]
            case let sum:
                guard values[2].integer == 0 else { return nil }
                summary.sum = [(sum.integer ?? 0, -Self.decimals)]
            }
        }
        return summary
    }
}

extension ColumnarValue {
    var integer: Int128? { if case .integer(let value) = self { value } else { nil } }
}
#endif
