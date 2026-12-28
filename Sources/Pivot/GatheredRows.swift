// SPDX-License-Identifier: Apache-2.0
import JSON

/// What a database adapter knows about the rows of a ``PivotSource`` that it
/// has gathered: each of them stands for one or more rows of the database
/// that agree in every column the evaluation reads by value.
package struct GatheredRows: Sendable {
    /// What the database computed of one measure over the rows behind a gathered one.
    package struct Summary: Sendable {
        /// The rows with a value.
        package var count: Int
        /// The sum is the total of `units × 10^exponent`.
        package var sum: [(units: Int128, exponent: Int)]
        package var least: JSON?
        package var greatest: JSON?
        /// Only known where no two gathered rows fall into the same group.
        package var distinct: Int?

        package init(count: Int, sum: [(units: Int128, exponent: Int)] = [], least: JSON? = nil, greatest: JSON? = nil,
                     distinct: Int? = nil) {
            self.count = count
            self.sum = sum
            self.least = least
            self.greatest = greatest
            self.distinct = distinct
        }
    }

    /// All columns there are, also those that weren't read.
    package var columnNames: Set<String>
    /// How many rows each gathered row stands for.
    package var counts: [Int]
    /// By the position of the measure. Without an entry it is computed from the values of its column.
    package var summaries: [Int: [Summary]]

    package init(columnNames: Set<String>, counts: [Int] = [], summaries: [Int: [Summary]] = [:]) {
        self.columnNames = columnNames
        self.counts = counts
        self.summaries = summaries
    }
}

extension PivotDefinition {
    /// Evaluates rows that a database has gathered. The result's `sourceRows` are positions of gathered rows.
    package func evaluate(_ source: PivotSource, gathered: GatheredRows, limits: PivotLimits) throws -> PivotResult {
        var evaluation = try Evaluation(definition: self, source: source, gathered: gathered, limits: limits)
        return try evaluation.run()
    }

    /// Finds the mistakes that need no rows, only the names of the columns.
    package func check(_ columns: [PivotSource.Column], among columnNames: Set<String>, limits: PivotLimits) throws {
        try Evaluation(definition: self, source: PivotSource(columns: columns, rows: []),
                       gathered: GatheredRows(columnNames: columnNames), limits: limits).check()
    }
}

extension Evaluation {
    /// The measure of a group from what the database computed of its parts.
    func combine(_ parts: [GatheredRows.Summary], for measure: Definition.Measure, at path: String) throws
        -> (value: JSON?, isRounded: Bool) {
        let count = parts.reduce(0) { $0 + $1.count }
        let empty = measure.empty.map { JSON.number($0) }
        func integer(_ value: Int) -> JSON { .number(JSONNumber(integer: value)) }
        func total() -> ExactDecimal {
            parts.reduce(.zero) { $1.sum.reduce($0) { $0 + ExactDecimal($1.units, exponent: $1.exponent) } }
        }
        func extreme(_ values: [JSON], _ precedes: (JSON, JSON) -> Bool?) throws -> JSON? {
            try values.dropFirst().reduce(values.first) { best, value in
                guard let isBetter = precedes(value, best!) else {
                    throw PivotError(.wrongType, at: path, "\(measure.column!) mixes numbers, texts or other values.")
                }
                return isBetter ? value : best
            }
        }
        switch measure.operation {
        case .count: return (count == 0 ? empty ?? integer(0) : integer(count), false)
        case .countDistinct:
            precondition(parts.count < 2, "distinct values of two parts can overlap")
            return (count == 0 ? empty ?? integer(0) : integer(parts[0].distinct!), false)
        case _ where count == 0: return (empty, false)
        case .sum: return try (total().json(at: path), false)
        case .mean:
            let mean = total().divided(by: ExactDecimal(count), digits: definition.digits)
            return try (mean.value.json(at: path), mean.isRounded)
        case .min: return try (extreme(parts.compactMap(\.least)) { Self.isLess($0, $1) }, false)
        case .max: return try (extreme(parts.compactMap(\.greatest)) { Self.isLess($1, $0) }, false)
        default: preconditionFailure("\(measure.operation.name) needs the values themselves")
        }
    }
}
