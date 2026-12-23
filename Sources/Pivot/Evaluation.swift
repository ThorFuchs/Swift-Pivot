// SPDX-License-Identifier: Apache-2.0
import JSON

extension PivotDefinition {
    /// Evaluates the definition in memory.
    ///
    /// Rows keep the order in which their groups first appear unless the
    /// definition sorts or completes them. Checks for task cancellation.
    public func evaluate(_ source: PivotSource, limits: PivotLimits = PivotLimits()) throws -> PivotResult {
        var evaluation = try Evaluation(definition: self, source: source, limits: limits)
        return try evaluation.run()
    }
}

/// A cell while evaluating: a value, a bin, or nothing.
private enum Cell: Hashable {
    case value(JSON)
    /// The bin's position. Its edges are computed for the result.
    case bin(Int)
    case missing

    var json: JSON? { if case .value(let value) = self { value } else { nil } }

    /// `null` is written down in the source but carries no value.
    var hasValue: Bool { self != .missing && self != .value(.null) }
}

private struct Group {
    var cells: [Cell]
    var rows: [Int]
}

private struct Evaluation {
    typealias Definition = PivotDefinition

    let definition: Definition
    let source: PivotSource
    let limits: PivotLimits

    private let facts: [String: PivotSource.Column]
    private let bins: [String: BinScale]
    /// Values of the derived columns per source row.
    private var derived: [String: [Cell]] = [:]

    init(definition: Definition, source: PivotSource, limits: PivotLimits) throws {
        self.definition = definition
        self.source = source
        self.limits = limits
        var facts: [String: PivotSource.Column] = [:]
        for column in source.columns {
            guard facts.updateValue(column, forKey: column.name) == nil else {
                throw PivotError(.duplicateColumn, at: "columns", "Column \(column.name) is declared twice.")
            }
        }
        self.facts = facts
        var bins: [String: BinScale] = [:]
        for (index, derivation) in definition.derive.enumerated() {
            if case .bin(let declared) = derivation.operation {
                bins[derivation.name] = try BinScale(declared, at: "derive[\(index)]")
            }
        }
        self.bins = bins
    }

    mutating func run() throws -> PivotResult {
        guard source.rows.count <= limits.sourceRows else {
            throw PivotError(.limitExceeded, at: "rows", "The source has more than \(limits.sourceRows) rows.")
        }
        try checkShape()
        try checkSourceColumns()

        var rows = try filteredRows()
        let filteredCount = source.rows.count - rows.count
        let outside = try derive(&rows)

        let isSelection = !definition.select.isEmpty
        var table = isSelection ? select(rows) : try group(rows)
        try complete(&table)
        for index in definition.calculate.indices { try calculate(index, in: &table) }
        try filterGroups(&table)
        if let kept = table.topMembers, let column = definition.top?.column {
            let position = table.position(column)!
            table.groups.removeAll { !kept.contains($0.cells[position]) }
        }
        try sort(&table)
        if let limit = definition.limit { table.groups = Array(table.groups.prefix(limit)) }
        return try result(table, filtered: filteredCount, outside: outside)
    }

    // MARK: Checks

    private func checkShape() throws {
        let d = definition
        if !d.select.isEmpty, !d.groupBy.isEmpty || !d.measures.isEmpty || !d.complete.isEmpty || d.top != nil {
            throw PivotError(.contradiction, at: "select",
                             "select passes rows through and can't be combined with groupBy, measures, complete or top.")
        }
        if d.select.isEmpty, d.groupBy.isEmpty, d.measures.isEmpty {
            throw PivotError(.contradiction, at: "definition", "Name groupBy, measures or select.")
        }
        guard (1...1_000).contains(d.digits) else {
            throw PivotError(.contradiction, at: "digits", "digits has to be between 1 and 1000.")
        }
        if let limit = d.limit {
            guard limit >= 0 else { throw PivotError(.contradiction, at: "limit", "The limit can't be negative.") }
            guard !d.sort.isEmpty else {
                throw PivotError(.contradiction, at: "limit", "A limit needs sort, otherwise the cut is arbitrary.")
            }
        }
        var names: Set<String> = []
        func claim(_ name: String, _ path: String) throws {
            guard names.insert(name).inserted else {
                throw PivotError(.duplicateColumn, at: path, "Column \(name) already exists.")
            }
        }
        for (index, name) in d.groupBy.enumerated() {
            for output in outputNames(name) { try claim(output, "groupBy[\(index)]") }
            names.insert(name)
        }
        for (index, name) in d.select.enumerated() {
            for output in outputNames(name) { try claim(output, "select[\(index)]") }
            names.insert(name)
        }
        for (index, measure) in d.measures.enumerated() {
            try claim(measure.name, "measures[\(index)].as")
            if measure.operation != .count, measure.column == nil {
                throw PivotError(.contradiction, at: "measures[\(index)]", "\(measure.operation.rawValue) needs a column.")
            }
            if measure.operation == .sum, let column = measure.column, facts[column]?.isAdditive == false {
                throw PivotError(.notAdditive, at: "measures[\(index)]",
                                 "The values of \(column) are declared not to add up, so their sum means nothing.")
            }
        }
        for (index, calculation) in d.calculate.enumerated() {
            try claim(calculation.name, "calculate[\(index)].as")
            if [.cumulative, .difference].contains(calculation.operation), calculation.order.isEmpty {
                throw PivotError(.contradiction, at: "calculate[\(index)]", "\(calculation.operation.rawValue) needs an order.")
            }
        }
        for (index, completion) in d.complete.enumerated() {
            guard d.groupBy.contains(completion.column) else {
                throw PivotError(.unknownColumn, at: "complete[\(index)]", "\(completion.column) isn't in groupBy.")
            }
            if completion.values != nil, bins[completion.column] != nil {
                throw PivotError(.contradiction, at: "complete[\(index)].values", "The bins already declare their domain.")
            }
            if let values = completion.values, Set(values).count != values.count {
                throw PivotError(.contradiction, at: "complete[\(index)].values", "A value is listed twice.")
            }
        }
        if let top = d.top {
            guard top.count > 0 else { throw PivotError(.contradiction, at: "top.count", "The count has to be positive.") }
            guard d.groupBy.contains(top.column) else {
                throw PivotError(.unknownColumn, at: "top.column", "\(top.column) isn't in groupBy.")
            }
            guard d.measures.contains(where: { $0.name == top.measure }) else {
                throw PivotError(.unknownColumn, at: "top.by", "\(top.measure) isn't a measure.")
            }
            if top.others != nil {
                if bins[top.column] != nil {
                    throw PivotError(.contradiction, at: "top.others", "Bins are ordered and can't be gathered under a label.")
                }
                if d.complete.contains(where: { $0.column == top.column && $0.values != nil }) {
                    throw PivotError(.contradiction, at: "top.others", "The domain of \(top.column) is declared in complete.")
                }
            }
        }
    }

    private func outputNames(_ column: String) -> [String] {
        guard let scale = bins[column] else { return [column] }
        return [scale.declared.lowerName ?? "\(column).lower", scale.declared.upperName ?? "\(column).upper"]
    }

    /// A misspelt column would otherwise look like missing values.
    private func checkSourceColumns() throws {
        var present = Set(facts.keys)
        for row in source.rows { for member in row { present.insert(member.key.string) } }
        let isEmpty = source.rows.isEmpty
        func check(_ column: String, _ path: String) throws {
            if !present.contains(column), !isEmpty {
                throw PivotError(.unknownColumn, at: path, "The source has no column \(column).")
            }
        }
        let d = definition
        for (index, condition) in d.filter.enumerated() { try check(condition.column, "filter[\(index)].column") }
        for (index, derivation) in d.derive.enumerated() {
            try check(derivation.column, "derive[\(index)].column")
            guard present.insert(derivation.name).inserted else {
                throw PivotError(.duplicateColumn, at: "derive[\(index)].as", "Column \(derivation.name) already exists.")
            }
        }
        for (index, name) in d.groupBy.enumerated() { try check(name, "groupBy[\(index)]") }
        for (index, name) in d.select.enumerated() { try check(name, "select[\(index)]") }
        for (index, measure) in d.measures.enumerated() {
            guard let column = measure.column else { continue }
            try check(column, "measures[\(index)].column")
            if bins[column] != nil {
                throw PivotError(.wrongType, at: "measures[\(index)].column", "\(column) is a bin and can't be measured.")
            }
        }
    }

    // MARK: Source rows

    private func cell(_ column: String, _ row: Int) -> Cell {
        if let values = derived[column] { return values[row] }
        return source.rows[row][column].map { .value($0) } ?? .missing
    }

    private func filteredRows() throws -> [Int] {
        guard !definition.filter.isEmpty else { return Array(source.rows.indices) }
        var kept: [Int] = []
        for row in source.rows.indices {
            try checkpoint(row)
            let passes = try definition.filter.enumerated().allSatisfy { index, condition in
                try Self.meets(cell(condition.column, row), condition.test, at: "filter[\(index)]", row: row)
            }
            if passes { kept.append(row) }
        }
        return kept
    }

    private mutating func derive(_ rows: inout [Int]) throws -> Int {
        var outside: Set<Int> = []
        for (index, derivation) in definition.derive.enumerated() {
            let path = "derive[\(index)]"
            var values = [Cell](repeating: .missing, count: source.rows.count)
            for row in rows where !outside.contains(row) {
                try checkpoint(row)
                let input = cell(derivation.column, row)
                guard let value = input.json, input.hasValue else {
                    if case .bin = input { throw PivotError(.wrongType, at: path, "\(derivation.column) is a bin.") }
                    values[row] = input
                    continue
                }
                switch derivation.operation {
                case .bin(let declared):
                    guard let number = value.numberValue else {
                        throw PivotError(.wrongType, at: path, row: row, "\(derivation.column) has to be a number to be binned.")
                    }
                    if let position = try bins[derivation.name]!.position(of: exact(number, path, row), at: path, row: row) {
                        values[row] = .bin(position)
                    } else if declared.outside == .drop {
                        outside.insert(row)
                    } else {
                        throw PivotError(.outsideDomain, at: path, row: row, "\(number) lies outside the declared bins.")
                    }
                case .datePart(let part):
                    guard let text = value.stringValue, let date = CalendarDate(text) else {
                        throw PivotError(.invalidDate, at: path, row: row, "\(value) isn't an ISO 8601 date such as 2026-01-31.")
                    }
                    values[row] = .value(.string(date.text(part)))
                }
            }
            derived[derivation.name] = values
        }
        if !outside.isEmpty { rows.removeAll { outside.contains($0) } }
        return outside.count
    }

    // MARK: Groups

    private struct Table {
        var columns: [PivotResult.Column]
        var groups: [Group]
        /// The members `top` keeps, applied after `calculate`.
        var topMembers: Set<Cell>?

        func position(_ name: String) -> Int? { columns.firstIndex { $0.name == name } }
    }

    private func select(_ rows: [Int]) -> Table {
        Table(columns: definition.select.map { name in
            let isMeasure = rows.contains { cell(name, $0).json?.numberValue != nil }
            return PivotResult.Column(name: name, role: isMeasure ? .measure : .dimension, unit: unit(name),
                                      isAdditive: isMeasure ? facts[name]?.isAdditive : false, isRounded: false)
        }, groups: rows.map { row in Group(cells: definition.select.map { cell($0, row) }, rows: [row]) })
    }

    private func unit(_ column: String) -> String? {
        if let unit = facts[column]?.unit { return unit }
        guard let derivation = definition.derive.first(where: { $0.name == column }), case .bin = derivation.operation else {
            return nil
        }
        return facts[derivation.column]?.unit
    }

    private func partition(_ rows: [Int], by columns: [String], renaming: (column: Int, map: (Cell) -> Cell)? = nil)
        throws -> [Group] {
        var positions: [[Cell]: Int] = [:]
        var groups: [Group] = []
        for (count, row) in rows.enumerated() {
            try checkpoint(count)
            var key = columns.map { cell($0, row) }
            if let renaming { key[renaming.column] = renaming.map(key[renaming.column]) }
            if let position = positions[key] {
                groups[position].rows.append(row)
            } else {
                positions[key] = groups.count
                groups.append(Group(cells: key, rows: [row]))
                try checkSize(groups.count)
            }
        }
        return groups
    }

    private func group(_ rows: [Int]) throws -> Table {
        let d = definition
        var kept: Set<Cell>?
        var renaming: (column: Int, map: (Cell) -> Cell)?
        if let top = d.top {
            let index = d.measures.firstIndex { $0.name == top.measure }!
            let members = try partition(rows, by: [top.column]).map { member in
                let value = try measure(index, member.rows).value
                if let value, value.numberValue == nil {
                    throw PivotError(.wrongType, at: "top.by", "\(top.measure) has to be a number to rank by, not \(value).")
                }
                return (cell: member.cells[0], value: value?.numberValue)
            }
            // Members without a value come last; equal ones keep their first appearance.
            let ranked = members.enumerated().sorted { a, b in
                switch (a.element.value, b.element.value) {
                case (let x?, let y?): x == y ? a.offset < b.offset : x > y
                case (_?, nil): true
                case (nil, _?): false
                case (nil, nil): a.offset < b.offset
                }
            }.map(\.element.cell)
            let best = Set(ranked.prefix(top.count))
            if let label = top.others {
                let other = Cell.value(.string(label))
                guard !ranked.contains(other) else {
                    throw PivotError(.contradiction, at: "top.others", "\(label) is already a value of \(top.column).")
                }
                renaming = (d.groupBy.firstIndex(of: top.column)!, { best.contains($0) ? $0 : other })
            } else {
                kept = best
            }
        }

        var groups = d.groupBy.isEmpty ? [Group(cells: [], rows: rows)] : try partition(rows, by: d.groupBy, renaming: renaming)
        var columns = d.groupBy.map {
            PivotResult.Column(name: $0, role: .dimension, unit: unit($0), isAdditive: false, isRounded: false)
        }
        for (index, declared) in d.measures.enumerated() {
            var isRounded = false
            for position in groups.indices {
                try checkpoint(position)
                let (value, rounded) = try measure(index, groups[position].rows)
                groups[position].cells.append(value.map { .value($0) } ?? .missing)
                isRounded = isRounded || rounded
            }
            let isCount = [.count, .countDistinct].contains(declared.operation)
            let isAdditive: Bool? = switch declared.operation {
            case .count: true
            case .sum: facts[declared.column!]?.isAdditive
            case .countDistinct, .mean, .min, .max: false
            }
            columns.append(PivotResult.Column(name: declared.name, role: .measure, unit: isCount ? nil : declared.column.flatMap(unit),
                                              isAdditive: isAdditive, isRounded: isRounded))
        }
        return Table(columns: columns, groups: groups, topMembers: kept)
    }

    private func measure(_ index: Int, _ rows: [Int]) throws -> (value: JSON?, isRounded: Bool) {
        let measure = definition.measures[index]
        let path = "measures[\(index)]"
        guard let column = measure.column else { return (.number(JSONNumber(integer: rows.count)), false) }

        let empty = measure.empty.map { JSON.number($0) }
        func number(_ value: JSON, _ row: Int) throws -> ExactDecimal {
            guard let number = value.numberValue else {
                throw PivotError(.wrongType, at: path, row: row, "\(measure.operation.rawValue) needs numbers, \(column) is \(value).")
            }
            return try exact(number, path, row)
        }
        let values = rows.compactMap { row -> (JSON, Int)? in
            let cell = cell(column, row)
            return cell.hasValue ? cell.json.map { ($0, row) } : nil
        }
        switch measure.operation {
        case .count:
            return (values.isEmpty ? empty ?? .number(JSONNumber(integer: 0)) : .number(JSONNumber(integer: values.count)), false)
        case .countDistinct:
            return (values.isEmpty ? empty ?? .number(JSONNumber(integer: 0))
                : .number(JSONNumber(integer: Set(values.map(\.0)).count)), false)
        case .sum, .mean:
            guard !values.isEmpty else { return (empty, false) }
            var total = ExactDecimal.zero
            for (value, row) in values { total = try total + number(value, row) }
            guard measure.operation == .mean else { return (total.json, false) }
            let mean = total.divided(by: ExactDecimal(values.count), digits: definition.digits)
            return (mean.value.json, mean.isRounded)
        case .min, .max:
            guard var best = values.first?.0 else { return (empty, false) }
            guard best.numberValue != nil || best.stringValue != nil else {
                throw PivotError(.wrongType, at: path, row: values[0].1, "\(column) has to hold numbers or texts.")
            }
            for (value, row) in values.dropFirst() {
                guard let isLess = Self.isLess(value, best) else {
                    throw PivotError(.wrongType, at: path, row: row, "\(column) mixes numbers, texts or other values.")
                }
                if measure.operation == .min ? isLess : Self.isLess(best, value)! { best = value }
            }
            return (best, false)
        }
    }

    private func complete(_ table: inout Table) throws {
        let d = definition
        guard !d.complete.isEmpty else { return }
        let dimensions = d.groupBy.count
        // Every dimension's members in order, and the combinations of the dimensions left as they are.
        var domains: [[Cell]] = []
        for (position, name) in d.groupBy.enumerated() {
            var seen: Set<Cell> = []
            let occurring = table.groups.map { $0.cells[position] }.filter { seen.insert($0).inserted }
            guard let index = d.complete.firstIndex(where: { $0.column == name }) else {
                domains.append(occurring)
                continue
            }
            let unplaced = occurring.filter { !$0.hasValue }
            if let values = d.complete[index].values {
                let domain = values.map { Cell.value($0) }
                let known = Set(domain)
                if let stray = table.groups.first(where: { $0.cells[position].hasValue && !known.contains($0.cells[position]) }) {
                    throw PivotError(.outsideDomain, at: "complete[\(index)]", row: stray.rows.first,
                                     "\(stray.cells[position].json?.description ?? "A value") isn't in the declared domain of \(name).")
                }
                domains.append(domain + unplaced.filter { !known.contains($0) })
            } else if let scale = bins[name] {
                let positions = occurring.compactMap { if case .bin(let bin) = $0 { bin } else { nil } }
                let range = try scale.range(covering: positions, limit: limits.resultRows, at: "complete[\(index)]")
                domains.append(range.map { .bin($0) } + unplaced)
            } else {
                domains.append(occurring)
            }
        }
        let completed = Set(d.complete.map(\.column))
        let fixed = d.groupBy.indices.filter { !completed.contains(d.groupBy[$0]) }
        let open = d.groupBy.indices.filter { completed.contains(d.groupBy[$0]) }

        var existing: [[Cell]: Group] = [:]
        var bases: [[Cell]] = []
        var seenBases: Set<[Cell]> = []
        for group in table.groups {
            let key = Array(group.cells.prefix(dimensions))
            existing[key] = group
            let base = fixed.map { key[$0] }
            if seenBases.insert(base).inserted { bases.append(base) }
        }
        if fixed.isEmpty { bases = [[]] }
        var size = bases.count
        for position in open {
            let (product, overflow) = size.multipliedReportingOverflow(by: domains[position].count)
            guard !overflow else { throw PivotError(.limitExceeded, at: "complete", "The completed table is too large.") }
            size = product
        }
        try checkSize(size)

        let emptyMeasures: [Cell] = try d.measures.indices.map { try measure($0, []).value.map { .value($0) } ?? .missing }
        var keys: [[Cell]] = bases.map { base in
            var key = [Cell](repeating: .missing, count: dimensions)
            for (position, cell) in zip(fixed, base) { key[position] = cell }
            return key
        }
        for position in open {
            keys = keys.flatMap { key in
                domains[position].map { member in
                    var key = key
                    key[position] = member
                    return key
                }
            }
        }
        // The grid follows the order of groupBy, whichever dimensions were completed.
        let ranks = domains.map { domain in Dictionary(uniqueKeysWithValues: domain.enumerated().map { ($1, $0) }) }
        table.groups = keys.map { key in (key, zip(ranks, key).map { $0[$1]! }) }
            .sorted { $0.1.lexicographicallyPrecedes($1.1) }
            .map { key, _ in existing[key] ?? Group(cells: key + emptyMeasures, rows: []) }
    }

    // MARK: Result rows

    private func calculate(_ index: Int, in table: inout Table) throws {
        let calculation = definition.calculate[index]
        let path = "calculate[\(index)]"
        func position(_ name: String, _ member: String) throws -> Int {
            guard let position = table.position(name) else {
                throw PivotError(.unknownColumn, at: "\(path).\(member)", "The result has no column \(name).")
            }
            return position
        }
        let column = try position(calculation.column, "column")
        let within = try calculation.within.map { try position($0, "within") }
        let base = table.columns[column]
        if [.share, .cumulative].contains(calculation.operation), base.isAdditive == false {
            throw PivotError(.notAdditive, at: path,
                             "\(calculation.column) doesn't add up, so a \(calculation.operation.rawValue) of it means nothing.")
        }
        let values: [ExactDecimal?] = try table.groups.map { group in
            let cell = group.cells[column]
            guard cell.hasValue else { return nil }
            guard let number = cell.json?.numberValue else {
                throw PivotError(.wrongType, at: path, row: group.rows.first, "\(calculation.column) has to hold numbers.")
            }
            return try exact(number, path, group.rows.first)
        }
        var partitions: [[Cell]: Int] = [:]
        var members: [[Int]] = []
        for (row, group) in table.groups.enumerated() {
            let key = within.map { group.cells[$0] }
            if let partition = partitions[key] {
                members[partition].append(row)
            } else {
                partitions[key] = members.count
                members.append([row])
            }
        }

        var output = [Cell](repeating: .missing, count: table.groups.count)
        var isRounded = false
        for partition in members {
            try Task.checkCancellation()
            switch calculation.operation {
            case .share:
                let total = partition.reduce(ExactDecimal.zero) { sum, row in values[row].map { sum + $0 } ?? sum }
                guard !total.isZero else { continue }
                for row in partition {
                    guard let value = values[row] else { continue }
                    let share = value.divided(by: total, digits: definition.digits)
                    output[row] = .value(share.value.json)
                    isRounded = isRounded || share.isRounded
                }
            case .cumulative:
                var total = ExactDecimal.zero
                for row in try ordered(partition, by: calculation.order, in: table, at: "\(path).order") {
                    guard let value = values[row] else { continue }
                    total = total + value
                    output[row] = .value(total.json)
                }
            case .difference:
                var previous: ExactDecimal?
                for row in try ordered(partition, by: calculation.order, in: table, at: "\(path).order") {
                    if let previous, let value = values[row] { output[row] = .value((value - previous).json) }
                    previous = values[row]
                }
            case .rank:
                let present = partition.compactMap { row in values[row].map { _ in (row, table.groups[row].cells[column].json!.numberValue!) } }
                    .sorted { $0.1 > $1.1 }
                var rank = 1
                for (position, (row, value)) in present.enumerated() {
                    if position > 0, value != present[position - 1].1 { rank = position + 1 }
                    output[row] = .value(.number(JSONNumber(integer: rank)))
                }
            }
        }
        for row in output.indices { table.groups[row].cells.append(output[row]) }
        let isAdditive: Bool? = calculation.operation == .share && calculation.within.isEmpty ? base.isAdditive : false
        let keepsUnit = [.cumulative, .difference].contains(calculation.operation)
        table.columns.append(PivotResult.Column(name: calculation.name, role: .measure, unit: keepsUnit ? base.unit : nil,
                                                isAdditive: isAdditive, isRounded: isRounded))
    }

    private func filterGroups(_ table: inout Table) throws {
        for (index, condition) in definition.having.enumerated() {
            guard let position = table.position(condition.column) else {
                throw PivotError(.unknownColumn, at: "having[\(index)].column", "The result has no column \(condition.column).")
            }
            table.groups = try table.groups.filter {
                try Self.meets($0.cells[position], condition.test, at: "having[\(index)]", row: $0.rows.first)
            }
        }
    }

    private func sort(_ table: inout Table) throws {
        guard !definition.sort.isEmpty else { return }
        let order = try ordered(Array(table.groups.indices), by: definition.sort, in: table, at: "sort")
        table.groups = order.map { table.groups[$0] }
    }

    private func ordered(_ rows: [Int], by keys: [Definition.SortKey], in table: Table, at path: String) throws -> [Int] {
        let positions = try keys.enumerated().map { index, key in
            guard let position = table.position(key.column) else {
                throw PivotError(.unknownColumn, at: "\(path)[\(index)]", "The result has no column \(key.column).")
            }
            return (position, key.isDescending)
        }
        return rows.sorted { a, b in
            for (position, isDescending) in positions {
                let x = table.groups[a].cells[position], y = table.groups[b].cells[position]
                switch (x.hasValue, y.hasValue) {
                case (true, false): return true
                case (false, true): return false
                case (false, false): continue
                case (true, true):
                    if Self.precedes(x, y) { return !isDescending }
                    if Self.precedes(y, x) { return isDescending }
                }
            }
            return a < b
        }
    }

    private func result(_ table: Table, filtered: Int, outside: Int) throws -> PivotResult {
        try checkSize(table.groups.count)
        var columns: [PivotResult.Column] = []
        for column in table.columns {
            for name in outputNames(column.name) {
                var output = column
                output.name = name
                columns.append(output)
            }
        }
        let rows = table.groups.map { group in
            PivotResult.Row(values: zip(table.columns, group.cells).flatMap { column, cell -> [JSON?] in
                guard let scale = bins[column.name] else { return [cell.json] }
                guard case .bin(let position) = cell else { return [cell.json, cell.json] }
                let edges = scale.edges(of: position)
                return [edges.lower, edges.upper]
            }, sourceRows: group.rows)
        }
        return PivotResult(columns: columns, rows: rows, filteredRows: filtered, rowsOutsideBins: outside)
    }

    // MARK: Values

    private func exact(_ number: JSONNumber, _ path: String, _ row: Int?) throws -> ExactDecimal {
        guard let value = ExactDecimal(number) else {
            throw PivotError(.limitExceeded, at: path, row: row,
                             "A number has more than \(ExactDecimal.maximumDigits) digits.")
        }
        return value
    }

    private func checkSize(_ count: Int) throws {
        guard count <= limits.resultRows else {
            throw PivotError(.limitExceeded, at: "result", "The result has more than \(limits.resultRows) rows.")
        }
    }

    private func checkpoint(_ step: Int) throws {
        if step & 1023 == 0 { try Task.checkCancellation() }
    }

    /// Compares two numbers or two texts by Unicode scalars; nil for anything else.
    private static func isLess(_ a: JSON, _ b: JSON) -> Bool? {
        if let x = a.numberValue, let y = b.numberValue { return x < y }
        if let x = a.stringValue, let y = b.stringValue { return x.unicodeScalars.lexicographicallyPrecedes(y.unicodeScalars) }
        return nil
    }

    private static func precedes(_ a: Cell, _ b: Cell) -> Bool {
        if case .bin(let x) = a, case .bin(let y) = b { return x < y }
        guard let x = a.json, let y = b.json else { return false }
        func kind(_ value: JSON) -> Int { value.numberValue != nil ? 0 : value.stringValue != nil ? 1 : 2 }
        return isLess(x, y) ?? (kind(x) < kind(y))
    }

    private static func meets(_ cell: Cell, _ test: Definition.Condition.Test, at path: String, row: Int?) throws -> Bool {
        if case .bin = cell {
            throw PivotError(.wrongType, at: path, "A bin can't be compared; filter the column it was made from.")
        }
        let value = cell.hasValue ? cell.json : nil
        func compare(_ operand: JSON, _ result: (Bool, Bool) -> Bool) throws -> Bool {
            guard let value else { return false }
            guard let less = isLess(value, operand), let greater = isLess(operand, value) else {
                throw PivotError(.wrongType, at: path, row: row, "\(value) can't be compared with \(operand).")
            }
            return result(less, greater)
        }
        switch test {
        case .isEqual(let operand): return value == operand
        case .isNotEqual(let operand): return value != operand
        case .isLess(let operand): return try compare(operand) { less, _ in less }
        case .isAtMost(let operand): return try compare(operand) { _, greater in !greater }
        case .isGreater(let operand): return try compare(operand) { _, greater in greater }
        case .isAtLeast(let operand): return try compare(operand) { less, _ in !less }
        case .isOneOf(let operands): return value.map(operands.contains) ?? false
        case .isPresent: return value != nil
        case .isMissing: return value == nil
        }
    }
}

// MARK: Bins

private struct BinScale {
    let declared: PivotDefinition.Bins
    private let bounds: [ExactDecimal]
    private let width: ExactDecimal
    private let origin: ExactDecimal

    init(_ declared: PivotDefinition.Bins, at path: String) throws {
        self.declared = declared
        func exact(_ number: JSONNumber, _ member: String) throws -> ExactDecimal {
            guard let value = ExactDecimal(number) else {
                throw PivotError(.limitExceeded, at: "\(path).\(member)", "The number has too many digits.")
            }
            return value
        }
        switch declared.division {
        case .edges(let edges):
            guard edges.count >= 2, zip(edges, edges.dropFirst()).allSatisfy({ $0 < $1 }) else {
                throw PivotError(.contradiction, at: "\(path).edges", "Bins need at least two edges that increase strictly.")
            }
            bounds = try edges.map { try exact($0, "edges") }
            width = .zero
            origin = .zero
        case .width(let size, let start):
            guard !size.isZero, !size.isNegative else {
                throw PivotError(.contradiction, at: "\(path).width", "The width has to be positive.")
            }
            bounds = []
            width = try exact(size, "width")
            origin = try exact(start, "origin")
        }
    }

    /// The bin that contains `value`, or nil beyond the declared edges.
    func position(of value: ExactDecimal, at path: String, row: Int) throws -> Int? {
        let isLeftClosed = declared.closure == .leftClosed
        guard bounds.isEmpty else {
            if value < bounds[0] || bounds[bounds.count - 1] < value { return nil }
            // The first edge above the value (left-closed) or not below it (right-closed).
            var low = 0, high = bounds.count
            while low < high {
                let middle = (low + high) / 2
                let isAbove = isLeftClosed ? value < bounds[middle] : !(bounds[middle] < value)
                if isAbove { high = middle } else { low = middle + 1 }
            }
            return min(max(low - 1, 0), bounds.count - 2)
        }
        let offset = value - origin
        // (a, b] is [a, b) mirrored.
        let quotient = isLeftClosed ? offset.flooredQuotient(by: width) : -((-offset).flooredQuotient(by: width)) - ExactDecimal(1)
        guard let position = quotient.integer else {
            throw PivotError(.limitExceeded, at: path, row: row, "The value is too many bins away from the origin.")
        }
        return position
    }

    /// The bins to list without gaps.
    func range(covering positions: [Int], limit: Int, at path: String) throws -> Range<Int> {
        guard bounds.isEmpty else { return 0..<(bounds.count - 1) }
        guard let first = positions.min(), let last = positions.max() else { return 0..<0 }
        let (count, overflow) = last.subtractingReportingOverflow(first)
        guard !overflow, count < limit else {
            throw PivotError(.limitExceeded, at: path, "The bins between the smallest and largest value exceed the limit.")
        }
        return first..<(last + 1)
    }

    func edges(of position: Int) -> (lower: JSON, upper: JSON) {
        guard bounds.isEmpty else { return (bounds[position].json, bounds[position + 1].json) }
        let lower = origin + width * ExactDecimal(position)
        return (lower.json, (lower + width).json)
    }
}

// MARK: Dates

/// A day of the proleptic Gregorian calendar, read from `YYYY-MM-DD` with or without a time.
private struct CalendarDate {
    let year: Int, month: Int, day: Int

    init?(_ text: String) {
        let bytes = Array(text.utf8)
        guard bytes.count == 10 || (bytes.count > 11 && [UInt8(ascii: "T"), UInt8(ascii: "t"), UInt8(ascii: " ")].contains(bytes[10])),
              bytes[4] == UInt8(ascii: "-"), bytes[7] == UInt8(ascii: "-") else { return nil }
        func number(_ range: Range<Int>) -> Int? {
            bytes[range].reduce(0 as Int?) { value, byte in
                guard let value, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) else { return nil }
                return value * 10 + Int(byte - UInt8(ascii: "0"))
            }
        }
        guard let year = number(0..<4), let month = number(5..<7), let day = number(8..<10),
              year > 0, (1...12).contains(month), (1...Self.days(in: month, of: year)).contains(day) else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    static func isLeap(_ year: Int) -> Bool { year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) }

    static func days(in month: Int, of year: Int) -> Int {
        [31, isLeap(year) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
    }

    func text(_ part: PivotDefinition.DatePart) -> String {
        func pad(_ value: Int, _ width: Int) -> String {
            let text = String(value)
            return String(repeating: "0", count: max(0, width - text.count)) + text
        }
        switch part {
        case .year: return pad(year, 4)
        case .quarter: return "\(pad(year, 4))-Q\((month + 2) / 3)"
        case .month: return "\(pad(year, 4))-\(pad(month, 2))"
        case .day: return "\(pad(year, 4))-\(pad(month, 2))-\(pad(day, 2))"
        case .week:
            let (weekYear, week) = isoWeek
            return "\(pad(weekYear, 4))-W\(pad(week, 2))"
        }
    }

    private var isoWeek: (year: Int, week: Int) {
        let dayOfYear = (1..<month).reduce(day) { $0 + Self.days(in: $1, of: year) }
        let week = (dayOfYear - Self.weekday(year, dayOfYear) + 10) / 7
        if week < 1 { return (year - 1, Self.weeks(in: year - 1)) }
        if week > Self.weeks(in: year) { return (year + 1, 1) }
        return (year, week)
    }

    /// Monday is 1, Sunday is 7.
    private static func weekday(_ year: Int, _ dayOfYear: Int) -> Int {
        let previous = year - 1
        let days = previous * 365 + previous / 4 - previous / 100 + previous / 400 + dayOfYear
        return (days - 1) % 7 + 1
    }

    private static func weeks(in year: Int) -> Int {
        let first = weekday(year, 1)
        return first == 4 || (first == 3 && isLeap(year)) ? 53 : 52
    }
}
