// SPDX-License-Identifier: Apache-2.0

/// Which columns a database adapter has to read for a definition, and which
/// measures the database can compute itself.
package struct GatheringPlan: Sendable {
    /// The columns whose values matter.
    package private(set) var byValue: Set<String> = []
    /// The columns of which only the period of a date matters, with true if that includes the hour.
    private var periods: [String: Bool] = [:]
    /// The positions of the measures that the database computes, ascending.
    package private(set) var summarized: [Int] = []
    /// Whether rows that agree in the columns can leave the database as one.
    package let isGrouped: Bool
    /// The columns to read, sorted by name.
    package private(set) var columns: [String] = []

    /// - Parameters:
    ///   - columnNames: The columns of the table.
    ///   - testsConditions: Whether the conditions are tested in memory.
    ///   - refused: Measures that the database can't compute exactly.
    ///   - splitsGroups: Whether the database can return several rows for one combination of values.
    package init(_ definition: PivotDefinition, columnNames: Set<String>, testsConditions: Bool, refused: Set<Int> = [],
                 splitsGroups: Bool = false) {
        let d = definition
        isGrouped = d.select.isEmpty && d.unpivot == nil
        if testsConditions { for condition in d.filter { condition.collectColumns(into: &byValue) } }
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

        var distinct: [Int] = []
        for (index, measure) in d.measures.enumerated() {
            for condition in measure.filter { condition.collectColumns(into: &byValue) }
            byValue.formUnion(measure.operation.order.map(\.column))
            guard let column = measure.column else { continue }
            if isGrouped, columnNames.contains(column), !refused.contains(index), measure.weight == nil, measure.filter.isEmpty {
                if [.count, .sum, .mean, .min, .max].contains(measure.operation) { summarized.append(index); continue }
                if measure.operation == .countDistinct { distinct.append(index); continue }
            }
            byValue.insert(column)
            if let weight = measure.weight { byValue.insert(weight) }
        }
        // Distinct values can't be put together from parts, so every row the database returns has to be a whole group.
        let mergesMembers = d.top.map { $0.others != nil || d.groupBy.count > 1 } ?? false
        if d.derive.isEmpty, !mergesMembers, !splitsGroups, byValue == Set(d.groupBy) {
            summarized = (summarized + distinct).sorted()
        } else {
            for index in distinct { byValue.insert(d.measures[index].column!) }
        }
        // Derived and unpivoted columns aren't in the table.
        columns = byValue.union(periods.keys).intersection(columnNames).sorted()
    }

    /// If only the period of a column's dates matters: whether that includes the hour.
    package func period(of column: String) -> Bool? { isGrouped && !byValue.contains(column) ? periods[column] : nil }
}

extension PivotDefinition.Condition {
    package func collectColumns(into columns: inout Set<String>) {
        switch self {
        case .column(let column, _): columns.insert(column)
        case .not(let inner): inner.collectColumns(into: &columns)
        case .any(let list), .all(let list): for inner in list { inner.collectColumns(into: &columns) }
        }
    }
}

extension PivotDefinition.Measure.Operation {
    package var adds: Bool { self == .sum || self == .mean }
}
