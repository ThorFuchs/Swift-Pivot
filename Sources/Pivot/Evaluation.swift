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
enum Cell: Hashable {
    case value(JSON)
    /// The bin's position. Its edges are computed for the result.
    case bin(Int)
    case missing

    var json: JSON? { if case .value(let value) = self { value } else { nil } }

    /// `null` is written down in the source but carries no value.
    var hasValue: Bool { self != .missing && self != .value(.null) }
}

struct Group {
    var cells: [Cell]
    var rows: [Int]
}

struct Evaluation {
    typealias Definition = PivotDefinition

    let definition: Definition
    let source: PivotSource
    /// Set if a database has gathered the source rows.
    let gathered: GatheredRows?
    let limits: PivotLimits

    /// What is known about the source's columns and those that `unpivot` and `derive` add.
    private(set) var facts: [String: PivotSource.Column]
    let bins: [String: BinScale]
    /// Calendar periods by the name of their derived column.
    let periods: [String: Definition.DatePart]
    /// Values of the derived columns per row.
    private var derived: [String: [Cell]] = [:]
    /// Derived columns with a division that didn't come out even.
    private var roundedColumns: Set<String> = []

    init(definition: Definition, source: PivotSource, gathered: GatheredRows? = nil, limits: PivotLimits) throws {
        self.definition = definition
        self.source = source
        self.gathered = gathered
        self.limits = limits
        var facts: [String: PivotSource.Column] = [:]
        for column in source.columns {
            guard facts.updateValue(column, forKey: column.name) == nil else {
                throw PivotError(.duplicateColumn, at: "columns", "Column \(column.name) is declared twice.")
            }
        }
        self.facts = facts
        var bins: [String: BinScale] = [:]
        var periods: [String: Definition.DatePart] = [:]
        for (index, derivation) in definition.derive.enumerated() {
            if case .bin(let declared) = derivation.operation {
                bins[derivation.name] = try BinScale(declared, at: "derive[\(index)]")
            }
            if case .datePart(let part) = derivation.operation { periods[derivation.name] = part }
        }
        self.bins = bins
        self.periods = periods
    }

    mutating func run() throws -> PivotResult {
        guard source.rows.count <= limits.sourceRows else {
            throw PivotError(.limitExceeded, at: "rows", "The source has more than \(limits.sourceRows) rows.")
        }
        try check()
        guard rowCount <= limits.sourceRows else {
            throw PivotError(.limitExceeded, at: "unpivot", "The source has more than \(limits.sourceRows) rows after unpivot.")
        }
        if let unpivot = definition.unpivot { learnFacts(of: unpivot) }

        var rows = try filteredRows()
        let filteredCount = weight(0..<rowCount) - weight(rows)
        let outside = try derive(&rows)

        let isSelection = !definition.select.isEmpty
        var table = isSelection ? select(rows) : try group(rows)
        try complete(&table)
        if let step = definition.pivot { try pivot(step, &table) }
        for index in definition.calculate.indices { try calculate(index, in: &table) }
        try filterGroups(&table)
        if let kept = table.topMembers, let column = definition.top?.column {
            let position = table.position(column)!
            table.groups.removeAll { !kept.contains($0.cells[position]) }
        }
        try sort(&table)
        if let limit = definition.limit { table.groups = Array(table.groups.prefix(limit)) }
        if let step = definition.sequence { try sequence(step, &table) }
        if let step = definition.expand { try expand(step, &table) }
        return try result(table, filtered: filteredCount, outside: outside)
    }

    // MARK: Checks

    func check() throws {
        try checkShape()
        try checkSourceColumns()
    }

    func checkShape() throws {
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
        for (index, condition) in d.filter.enumerated() { try check(condition, at: "filter[\(index)]") }
        for (index, derivation) in d.derive.enumerated() { try check(derivation, at: "derive[\(index)]") }
        for (index, condition) in d.having.enumerated() { try check(condition, at: "having[\(index)]") }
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
            try check(measure, at: "measures[\(index)]")
        }
        if let unpivot = d.unpivot { try check(unpivot) }
        if let pivot = d.pivot {
            guard !pivot.rows.contains(pivot.column), !pivot.rows.contains(pivot.value), pivot.column != pivot.value else {
                throw PivotError(.contradiction, at: "pivot", "rows, column and value have to be different columns.")
            }
            if bins[pivot.column] != nil {
                throw PivotError(.contradiction, at: "pivot.column", "Bins can't become columns.")
            }
            // Only these columns are left for the later steps.
            names = []
            for (index, name) in pivot.rows.enumerated() {
                for output in outputNames(name) { try claim(output, "pivot.rows[\(index)]") }
            }
            if let headings = pivot.headings {
                guard !headings.isEmpty, Set(headings.map(\.value)).count == headings.count else {
                    throw PivotError(.contradiction, at: "pivot.values", "Every value has to be listed once.")
                }
                for (index, heading) in headings.enumerated() { try claim(heading.name, "pivot.values[\(index)]") }
            }
            if let top = d.top, !pivot.rows.contains(top.column) {
                throw PivotError(.contradiction, at: "pivot.rows", "\(top.column) has to stay for top.")
            }
        }
        for (index, calculation) in d.calculate.enumerated() {
            try claim(calculation.name, "calculate[\(index)].as")
            try check(calculation, at: "calculate[\(index)]")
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
                if d.complete.contains(where: { $0.column == top.column && ($0.values != nil || periods[top.column] != nil) }) {
                    throw PivotError(.contradiction, at: "top.others", "The domain of \(top.column) is declared in complete.")
                }
            }
        }
        if let sequence = d.sequence {
            guard !sequence.step.isZero, !sequence.step.isNegative else {
                throw PivotError(.contradiction, at: "sequence.step", "The step has to be positive.")
            }
            guard sequence.reversal > 0 else {
                throw PivotError(.contradiction, at: "sequence.reversal", "It takes at least one step to turn around.")
            }
            guard !sequence.order.isEmpty else {
                throw PivotError(.contradiction, at: "sequence", "sequence needs an order.")
            }
        }
        if let grid = d.expand?.grid, grid.columns < 1 {
            throw PivotError(.contradiction, at: "expand.grid.columns", "The grid needs at least one column.")
        }
    }

    private func check(_ unpivot: Definition.Unpivot) throws {
        guard !unpivot.columns.isEmpty else {
            throw PivotError(.contradiction, at: "unpivot.columns", "Name at least one column.")
        }
        guard Set(unpivot.columns.map(\.column)).count == unpivot.columns.count else {
            throw PivotError(.contradiction, at: "unpivot.columns", "A column is listed twice.")
        }
        guard Set(unpivot.columns.map(\.label)).count == unpivot.columns.count else {
            throw PivotError(.contradiction, at: "unpivot.columns", "Two columns have the same label.")
        }
        guard unpivot.name != unpivot.value else {
            throw PivotError(.duplicateColumn, at: "unpivot", "name and value have to be different columns.")
        }
    }

    private func check(_ derivation: Definition.Derivation, at path: String) throws {
        switch derivation.operation {
        case .round(let step, _): try checkStep(step, at: "\(path).to")
        case .daysSince(.date(let text)):
            guard CalendarDate(text) != nil else {
                throw PivotError(.invalidDate, at: "\(path).with.date", "\(text) isn't an ISO 8601 date such as 2026-01-31.")
            }
        case .recode(let recodings, _):
            var seen: Set<JSON> = []
            for (index, recoding) in recodings.enumerated() {
                guard recoding.values.allSatisfy({ seen.insert($0).inserted }) else {
                    throw PivotError(.contradiction, at: "\(path).values[\(index)].from", "A value is listed twice.")
                }
            }
        case .bin, .datePart, .arithmetic, .absolute, .daysSince, .join, .number: break
        }
    }

    private func checkStep(_ step: JSONNumber, at path: String) throws {
        guard !step.isZero, !step.isNegative else { throw PivotError(.contradiction, at: path, "The step has to be positive.") }
        _ = try exact(step, path, nil)
    }

    private func check(_ measure: Definition.Measure, at path: String) throws {
        let name = measure.operation.name
        if measure.operation != .count, measure.column == nil {
            throw PivotError(.contradiction, at: path, "\(name) needs a column.")
        }
        if measure.weight != nil, measure.operation != .mean {
            throw PivotError(.contradiction, at: "\(path).weight", "Only a mean has weights.")
        }
        for (index, condition) in measure.filter.enumerated() { try check(condition, at: "\(path).filter[\(index)]") }
        switch measure.operation {
        case .first(let order), .last(let order):
            guard !order.isEmpty else { throw PivotError(.contradiction, at: path, "\(name) needs an order.") }
        case .quantile(let probability, _):
            _ = try exact(probability, "\(path).probability", nil)
            guard !probability.isNegative, probability <= JSONNumber(integer: 1) else {
                throw PivotError(.contradiction, at: "\(path).probability", "The probability has to be between 0 and 1.")
            }
        case .lowerWhisker(let reach, _), .upperWhisker(let reach, _):
            _ = try exact(reach, "\(path).reach", nil)
            guard !reach.isNegative else {
                throw PivotError(.contradiction, at: "\(path).reach", "The reach can't be negative.")
            }
        default: break
        }
    }

    private func check(_ calculation: Definition.Calculation, at path: String) throws {
        var needsOrder = false
        switch calculation.operation {
        case .cumulative, .fill(.previous), .fill(.next), .fill(.linear): needsOrder = true
        case .smooth(let factor):
            needsOrder = true
            _ = try exact(factor, "\(path).factor", nil)
            guard !factor.isZero, !factor.isNegative, factor <= JSONNumber(integer: 1) else {
                throw PivotError(.contradiction, at: "\(path).factor", "The factor has to be above 0 and at most 1.")
            }
        case .round(let step, _): try checkStep(step, at: "\(path).to")
        case .difference(let reference), .ratio(let reference):
            switch reference {
            case .previous(let count):
                needsOrder = true
                guard count > 0 else { throw PivotError(.contradiction, at: "\(path).to", "previous has to be positive.") }
            case .first: needsOrder = true
            case .row(let condition): try check(condition, at: "\(path).to.row")
            case .column: break
            }
        case .window(let window):
            needsOrder = true
            guard window.preceding >= 0, window.following >= 0, window.preceding < limits.resultRows,
                  window.following < limits.resultRows else {
                throw PivotError(.contradiction, at: path, "preceding and following can't be negative or beyond the limit.")
            }
        case .normalize(.domains(let domains)):
            for (index, domain) in domains.enumerated() {
                guard domain.partition.count == calculation.within.count else {
                    throw PivotError(.contradiction, at: "\(path).domains[\(index)].for", "It needs one value per column of within.")
                }
                guard domain.zero != domain.one else {
                    throw PivotError(.contradiction, at: "\(path).domains[\(index)]", "The domain is empty.")
                }
            }
            guard Set(domains.map(\.partition)).count == domains.count else {
                throw PivotError(.contradiction, at: "\(path).domains", "A partition has two domains.")
            }
        case .allocate(.units(let units)):
            guard units > 0 else { throw PivotError(.contradiction, at: "\(path).units", "There has to be a unit to allocate.") }
        case .allocate(.unitSize(let size, _)):
            guard !size.isZero, !size.isNegative else {
                throw PivotError(.contradiction, at: "\(path).unitSize", "The size of a unit has to be positive.")
            }
        case .share, .rank, .normalize, .arithmetic, .absolute, .fill: break
        }
        if needsOrder, calculation.order.isEmpty {
            throw PivotError(.contradiction, at: path, "\(calculation.operation.name) needs an order.")
        }
    }

    /// An empty `any` or `all` is a mistake rather than a way to say never or always.
    private func check(_ condition: Definition.Condition, at path: String) throws {
        switch condition {
        case .column: break
        case .not(let inner): try check(inner, at: "\(path).not")
        case .any(let list), .all(let list):
            let name = if case .any = condition { "any" } else { "all" }
            guard !list.isEmpty else { throw PivotError(.contradiction, at: "\(path).\(name)", "Name at least one condition.") }
            for (index, inner) in list.enumerated() { try check(inner, at: "\(path).\(name)[\(index)]") }
        }
    }

    func outputNames(_ column: String) -> [String] {
        guard let scale = bins[column] else { return [column] }
        return [scale.declared.lowerName ?? "\(column).lower", scale.declared.upperName ?? "\(column).upper"]
    }

    /// A misspelt column would otherwise look like missing values.
    func checkSourceColumns() throws {
        var present = Set(facts.keys)
        for row in source.rows { for member in row { present.insert(member.key.string) } }
        if let gathered { present.formUnion(gathered.columnNames) }
        let isEmpty = source.rows.isEmpty && gathered == nil
        func check(_ column: String, _ path: String) throws {
            if !present.contains(column), !isEmpty {
                throw PivotError(.unknownColumn, at: path, "The source has no column \(column).")
            }
        }
        let d = definition
        if let unpivot = d.unpivot {
            for (index, listed) in unpivot.columns.enumerated() { try check(listed.column, "unpivot.columns[\(index)]") }
            present.subtract(unpivot.columns.map(\.column))
            for (name, path) in [(unpivot.name, "unpivot.name"), (unpivot.value, "unpivot.value")] {
                guard present.insert(name).inserted else {
                    throw PivotError(.duplicateColumn, at: path, "Column \(name) already exists.")
                }
            }
        }
        func check(_ condition: Definition.Condition, _ path: String) throws {
            switch condition {
            case .column(let column, _): try check(column, "\(path).column")
            case .not(let inner): try check(inner, "\(path).not")
            case .any(let list): for (index, inner) in list.enumerated() { try check(inner, "\(path).any[\(index)]") }
            case .all(let list): for (index, inner) in list.enumerated() { try check(inner, "\(path).all[\(index)]") }
            }
        }
        for (index, condition) in d.filter.enumerated() { try check(condition, "filter[\(index)]") }
        for (index, derivation) in d.derive.enumerated() {
            try check(derivation.column, "derive[\(index)].column")
            for other in derivation.inputs.dropFirst() { try check(other, "derive[\(index)].with") }
            guard present.insert(derivation.name).inserted else {
                throw PivotError(.duplicateColumn, at: "derive[\(index)].as", "Column \(derivation.name) already exists.")
            }
        }
        for (index, name) in d.groupBy.enumerated() { try check(name, "groupBy[\(index)]") }
        for (index, name) in d.select.enumerated() { try check(name, "select[\(index)]") }
        for (index, measure) in d.measures.enumerated() {
            for (column, member) in [(measure.column, "column"), (measure.weight, "weight")] {
                guard let column else { continue }
                try check(column, "measures[\(index)].\(member)")
                if bins[column] != nil {
                    throw PivotError(.wrongType, at: "measures[\(index)].\(member)", "\(column) is a bin and can't be measured.")
                }
            }
            for (position, condition) in measure.filter.enumerated() { try check(condition, "measures[\(index)].filter[\(position)]") }
            for (position, key) in measure.operation.order.enumerated() { try check(key.column, "measures[\(index)].order[\(position)]") }
        }
    }

    // MARK: Source rows

    /// How many rows there are for the steps up to `groupBy`. After `unpivot`
    /// they are more than the source's: `columns.count` for each.
    var rowCount: Int { source.rows.count * (definition.unpivot?.columns.count ?? 1) }

    /// How many rows of the database a row stands for.
    func weight(_ row: Int) -> Int { gathered?.counts[origin(row)] ?? 1 }

    func weight(_ rows: some Collection<Int>) -> Int {
        gathered == nil ? rows.count : rows.reduce(0) { $0 + weight($1) }
    }

    /// The source row behind a row.
    func origin(_ row: Int) -> Int { row / (definition.unpivot?.columns.count ?? 1) }

    func cell(_ column: String, _ row: Int) -> Cell {
        if let values = derived[column] { return values[row] }
        guard let unpivot = definition.unpivot else { return source.rows[row][column].map { .value($0) } ?? .missing }
        let listed = unpivot.columns[row % unpivot.columns.count]
        if column == unpivot.name { return .value(listed.label) }
        return source.rows[origin(row)][column == unpivot.value ? listed.column : column].map { .value($0) } ?? .missing
    }

    /// Values of different units don't add up; otherwise the new column has what its columns share.
    private mutating func learnFacts(of unpivot: Definition.Unpivot) {
        let known = unpivot.columns.map { facts[$0.column] }
        let units = Set(known.map { $0?.unit })
        let additivity = Set(known.map { $0?.isAdditive })
        for listed in unpivot.columns { facts[listed.column] = nil }
        facts[unpivot.name] = nil
        facts[unpivot.value] = PivotSource.Column(
            unpivot.value, unit: units.count == 1 ? units.first! : nil,
            isAdditive: units.count > 1 || additivity.contains(false) ? false : additivity.count == 1 ? additivity.first! : nil)
    }

    func filteredRows() throws -> [Int] {
        guard !definition.filter.isEmpty else { return Array(0..<rowCount) }
        var kept: [Int] = []
        for row in 0..<rowCount {
            try checkpoint(row)
            let passes = try definition.filter.enumerated().allSatisfy { index, condition in
                try Self.meets(condition, at: "filter[\(index)]", row: origin(row)) { column, _ in cell(column, row) }
            }
            if passes { kept.append(row) }
        }
        return kept
    }

    private mutating func derive(_ rows: inout [Int]) throws -> Int {
        var outside: Set<Int> = []
        for (index, derivation) in definition.derive.enumerated() {
            let path = "derive[\(index)]"
            var values = [Cell](repeating: .missing, count: rowCount)
            for row in rows where !outside.contains(row) {
                try checkpoint(row)
                let input = cell(derivation.column, row)
                if case .join(_, let separator) = derivation.operation {
                    let texts = try derivation.inputs.flatMap { try self.texts($0, row, at: path) }
                    values[row] = texts.isEmpty ? .missing : .value(.string(texts.joined(separator: separator)))
                    continue
                }
                if case .recode(let recodings, _) = derivation.operation, !input.hasValue,
                   let recoding = recodings.first(where: { $0.values.contains(.null) }) {
                    values[row] = .value(recoding.result)
                    continue
                }
                guard let value = input.json, input.hasValue else {
                    if case .bin = input { throw PivotError(.wrongType, at: path, "\(derivation.column) is a bin.") }
                    values[row] = input
                    continue
                }
                switch derivation.operation {
                case .bin(let declared):
                    guard let number = value.numberValue else {
                        throw PivotError(.wrongType, at: path, row: origin(row), "\(derivation.column) has to be a number to be binned.")
                    }
                    let exact = try exact(number, path, origin(row))
                    if let position = try bins[derivation.name]!.position(of: exact, at: path, row: origin(row)) {
                        values[row] = .bin(position)
                    } else if declared.outside == .drop {
                        outside.insert(row)
                    } else {
                        throw PivotError(.outsideDomain, at: path, row: origin(row), "\(number) lies outside the declared bins.")
                    }
                case .datePart(let part):
                    guard let text = value.stringValue, let date = CalendarDate(text) else {
                        throw PivotError(.invalidDate, at: path, row: origin(row),
                                         "\(value) isn't an ISO 8601 date such as 2026-01-31.")
                    }
                    guard let period = date.value(part) else {
                        throw PivotError(.invalidDate, at: path, row: origin(row), "\(value) has no time to take the hour from.")
                    }
                    values[row] = .value(period)
                case .arithmetic(let arithmetic, let operand):
                    let result = try combine(value, arithmetic, operand, of: derivation.column, row, at: path)
                    values[row] = try result.map { .value(try $0.value.json(at: path, row: origin(row))) } ?? .missing
                    if result?.isRounded == true { roundedColumns.insert(derivation.name) }
                case .absolute, .round:
                    guard let number = value.numberValue else {
                        throw PivotError(.wrongType, at: path, row: origin(row), "\(derivation.column) has to be a number, not \(value).")
                    }
                    var result = try exact(number, path, origin(row))
                    if case .round(let step, let rounding) = derivation.operation {
                        let rounded = try round(result, to: step, rounding, at: path, row: origin(row))
                        result = rounded.value
                        if rounded.isRounded { roundedColumns.insert(derivation.name) }
                    } else if result.isNegative {
                        result = -result
                    }
                    values[row] = try .value(result.json(at: path, row: origin(row)))
                case .daysSince(let since):
                    let start: JSON
                    switch since {
                    case .date(let text): start = .string(text)
                    case .column(let other):
                        let cell = cell(other, row)
                        guard let value = cell.json, cell.hasValue else { continue }
                        start = value
                    }
                    let days = try [value, start].map { value in
                        guard let text = value.stringValue, let date = CalendarDate(text) else {
                            throw PivotError(.invalidDate, at: path, row: origin(row), "\(value) isn't an ISO 8601 date such as 2026-01-31.")
                        }
                        return date.dayNumber
                    }
                    values[row] = .value(.number(JSONNumber(integer: days[0] - days[1])))
                case .recode(let recodings, let unlisted):
                    if let recoding = recodings.first(where: { $0.values.contains(value) }) {
                        values[row] = .value(recoding.result)
                    } else {
                        switch unlisted {
                        case .keep: values[row] = input
                        case .value(let result): values[row] = .value(result)
                        case .reject: throw PivotError(.outsideDomain, at: path, row: origin(row), "\(value) isn't listed.")
                        }
                    }
                case .number:
                    if value.numberValue != nil {
                        values[row] = input
                    } else if let text = value.stringValue, let number = try? JSONNumber(parsing: text) {
                        _ = try exact(number, path, origin(row))
                        values[row] = .value(.number(number))
                    } else {
                        throw PivotError(.wrongType, at: path, row: origin(row), "\(value) isn't a number such as 12.5.")
                    }
                case .join: preconditionFailure("handled above, it also takes missing values")
                }
            }
            derived[derivation.name] = values
            facts[derivation.name] = try fact(of: derivation, at: path)
            let computes = switch derivation.operation {
            case .arithmetic, .absolute, .round: true
            default: false
            }
            if computes, derivation.inputs.contains(where: roundedColumns.contains) { roundedColumns.insert(derivation.name) }
        }
        if !outside.isEmpty { rows.removeAll { outside.contains($0) } }
        return weight(outside)
    }

    /// What a cell adds to a joined text: nothing, itself or the items of a list.
    private func texts(_ column: String, _ row: Int, at path: String) throws -> [String] {
        let cell = cell(column, row)
        if case .bin = cell { throw PivotError(.wrongType, at: path, "\(column) is a bin.") }
        guard let value = cell.json, cell.hasValue else { return [] }
        return try (value.arrayValue ?? [value]).map { item in
            if let text = item.stringValue { return text }
            // Equal numbers give equal texts, however they were written.
            if let number = item.numberValue { return try exact(number, path, origin(row)).json(at: path, row: origin(row)).description }
            guard item.booleanValue != nil else {
                throw PivotError(.wrongType, at: path, row: origin(row), "\(item) can't be part of a text.")
            }
            return item.description
        }
    }

    /// A multiple of `step`, and whether that changed the value.
    func round(_ value: ExactDecimal, to step: JSONNumber, _ rounding: Definition.Rounding, at path: String, row: Int?) throws
        -> (value: ExactDecimal, isRounded: Bool) {
        let step = try exact(step, path, nil)
        let (units, isExact) = try whole(value, of: step, rounding, at: path, row: row)
        return isExact ? (value, false) : (units * step, true)
    }

    /// How many steps the value is, as a whole number.
    func whole(_ value: ExactDecimal, of step: ExactDecimal, _ rounding: Definition.Rounding, at path: String, row: Int?) throws
        -> (count: ExactDecimal, isExact: Bool) {
        let below = value.flooredQuotient(by: step)
        let rest = value - below * step
        if rest.isZero { return (below, true) }
        let above = below + .one
        switch rounding {
        case .down: return (below, false)
        case .up: return (above, false)
        case .nearest:
            let twice = rest + rest
            if twice < step { return (below, false) }
            return (step < twice || !below.isEven ? above : below, false)
        case .exact: throw PivotError(.outsideDomain, at: "\(path).rounding", row: row, "\(value) isn't a multiple of \(step).")
        }
    }

    private func combine(_ value: JSON, _ arithmetic: Definition.Arithmetic, _ operand: Definition.Operand,
                         of column: String, _ row: Int, at path: String) throws -> (value: ExactDecimal, isRounded: Bool)? {
        func number(_ value: JSON, _ column: String) throws -> ExactDecimal {
            guard let number = value.numberValue else {
                throw PivotError(.wrongType, at: path, row: origin(row), "\(arithmetic.rawValue) needs numbers, \(column) is \(value).")
            }
            return try exact(number, path, origin(row))
        }
        let a = try number(value, column)
        let b: ExactDecimal
        switch operand {
        case .constant(let constant): b = try exact(constant, path, nil)
        case .column(let other):
            let cell = cell(other, row)
            if case .bin = cell { throw PivotError(.wrongType, at: path, "\(other) is a bin.") }
            guard let value = cell.json, cell.hasValue else { return nil }
            b = try number(value, other)
        }
        return apply(arithmetic, a, b)
    }

    /// Nil for a division by 0.
    func apply(_ arithmetic: Definition.Arithmetic, _ a: ExactDecimal, _ b: ExactDecimal) -> (value: ExactDecimal, isRounded: Bool)? {
        switch arithmetic {
        case .add: (a + b, false)
        case .subtract: (a - b, false)
        case .multiply: (a * b, false)
        case .divide: b.isZero ? nil : a.divided(by: b, digits: definition.digits)
        }
    }

    /// What follows about a derived column from the ones it is made of.
    private func fact(of derivation: Definition.Derivation, at path: String) throws -> PivotSource.Column {
        let input = facts[derivation.column]
        var fact = PivotSource.Column(derivation.name)
        switch derivation.operation {
        case .bin: fact.unit = input?.unit
        case .absolute, .round, .number:
            fact.unit = input?.unit
            fact.isAdditive = input?.isAdditive
        case .datePart, .daysSince, .recode, .join: break
        case .arithmetic(let arithmetic, .constant): (fact.unit, fact.isAdditive) = Self.fact(arithmetic, input?.unit, input?.isAdditive)
        case .arithmetic(let arithmetic, .column(let name)):
            (fact.unit, fact.isAdditive) = try Self.fact(arithmetic, (derivation.column, input?.unit, input?.isAdditive),
                                                         (name, facts[name]?.unit, facts[name]?.isAdditive), at: path)
        }
        return fact
    }

    /// Unit and additivity after combining a column with a constant. Multiplying can convert a unit, so it isn't kept.
    static func fact(_ arithmetic: Definition.Arithmetic, _ unit: String?, _ isAdditive: Bool?) -> (String?, Bool?) {
        ([.add, .subtract].contains(arithmetic) ? unit : nil, isAdditive)
    }

    /// Unit and additivity after combining two columns.
    static func fact(_ arithmetic: Definition.Arithmetic, _ a: (name: String, unit: String?, isAdditive: Bool?),
                     _ b: (name: String, unit: String?, isAdditive: Bool?), at path: String) throws -> (String?, Bool?) {
        guard [.add, .subtract].contains(arithmetic) else { return (nil, nil) }
        if let unit = a.unit, let other = b.unit, unit != other {
            throw PivotError(.contradiction, at: path, "\(a.name) is in \(unit) and \(b.name) in \(other).")
        }
        return (a.unit == b.unit ? a.unit : nil, a.isAdditive == b.isAdditive ? a.isAdditive : nil)
    }

    // MARK: Groups

    struct Table {
        var columns: [PivotResult.Column]
        var groups: [Group]
        /// The members `top` keeps, applied after `calculate`.
        var topMembers: Set<Cell>?

        func position(_ name: String) -> Int? { columns.firstIndex { $0.name == name } }
    }

    func select(_ rows: [Int]) -> Table {
        Table(columns: definition.select.map { name in
            let isMeasure = rows.contains { cell(name, $0).json?.numberValue != nil }
            return PivotResult.Column(name: name, role: isMeasure ? .measure : .dimension, unit: unit(name),
                                      isAdditive: isMeasure ? facts[name]?.isAdditive : false,
                                      isRounded: isMeasure && roundedColumns.contains(name))
        }, groups: rows.map { row in Group(cells: definition.select.map { cell($0, row) }, rows: [row]) })
    }

    func unit(_ column: String) -> String? { facts[column]?.unit }

    func partition(_ rows: [Int], by columns: [String], renaming: (column: Int, map: (Cell) -> Cell)? = nil)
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

    func group(_ rows: [Int]) throws -> Table {
        let d = definition
        for (index, measure) in d.measures.enumerated() where measure.operation == .sum {
            if let column = measure.column, facts[column]?.isAdditive == false {
                throw PivotError(.notAdditive, at: "measures[\(index)]",
                                 "The values of \(column) don't add up, so their sum means nothing.")
            }
        }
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
            let isAdditive: Bool? = switch declared.operation {
            case .count: true
            case .sum: facts[declared.column!]?.isAdditive
            default: false
            }
            // The unit of a variance would be a square.
            let hasUnit = switch declared.operation {
            case .count, .countDistinct, .variance: false
            default: true
            }
            if ![.count, .countDistinct].contains(declared.operation) {
                isRounded = isRounded || [declared.column, declared.weight].contains { $0.map(roundedColumns.contains) ?? false }
            }
            columns.append(PivotResult.Column(name: declared.name, role: .measure, unit: hasUnit ? declared.column.flatMap(unit) : nil,
                                              isAdditive: isAdditive, isRounded: isRounded))
        }
        return Table(columns: columns, groups: groups, topMembers: kept)
    }

    func measure(_ index: Int, _ rows: [Int]) throws -> (value: JSON?, isRounded: Bool) {
        let measure = definition.measures[index]
        let path = "measures[\(index)]"
        let rows = try measure.filter.isEmpty ? rows : rows.filter { row in
            try measure.filter.enumerated().allSatisfy { index, condition in
                try Self.meets(condition, at: "\(path).filter[\(index)]", row: origin(row)) { column, _ in cell(column, row) }
            }
        }
        guard let column = measure.column else { return (.number(JSONNumber(integer: weight(rows))), false) }

        let empty = measure.empty.map { JSON.number($0) }
        if let summaries = gathered?.summaries[index] { return try combine(rows.map { summaries[$0] }, for: measure, at: path) }
        func number(_ value: JSON, _ column: String, _ row: Int) throws -> ExactDecimal {
            guard let number = value.numberValue else {
                throw PivotError(.wrongType, at: path, row: origin(row), "\(measure.operation.name) needs numbers, \(column) is \(value).")
            }
            return try exact(number, path, origin(row))
        }
        let values = rows.compactMap { row -> (JSON, Int)? in
            let cell = cell(column, row)
            return cell.hasValue ? cell.json.map { ($0, row) } : nil
        }
        switch measure.operation {
        case .count:
            return (values.isEmpty ? empty ?? .number(JSONNumber(integer: 0)) : .number(JSONNumber(integer: weight(values.map(\.1)))), false)
        case .countDistinct:
            return (values.isEmpty ? empty ?? .number(JSONNumber(integer: 0))
                : .number(JSONNumber(integer: Set(values.map(\.0)).count)), false)
        case .min, .max:
            guard var best = values.first?.0 else { return (empty, false) }
            guard best.numberValue != nil || best.stringValue != nil else {
                throw PivotError(.wrongType, at: path, row: origin(values[0].1), "\(column) has to hold numbers or texts.")
            }
            for (value, row) in values.dropFirst() {
                guard let isLess = Self.isLess(value, best) else {
                    throw PivotError(.wrongType, at: path, row: origin(row), "\(column) mixes numbers, texts or other values.")
                }
                if measure.operation == .min ? isLess : Self.isLess(best, value)! { best = value }
            }
            return (best, false)
        case .first(let order), .last(let order):
            return try (end(of: values, in: order, isLast: measure.operation.name == "last", of: column, at: path) ?? empty, false)
        case .list:
            guard !values.isEmpty else { return (empty, false) }
            var seen: Set<JSON> = []
            let distinct = values.map(\.0).filter { seen.insert($0).inserted }.enumerated()
                .sorted { a, b in
                    let (x, y) = (Cell.value(a.element), Cell.value(b.element))
                    return Self.precedes(x, y) || (!Self.precedes(y, x) && a.offset < b.offset)
                }
            return (.array(distinct.map(\.element)), false)
        case .mean where measure.weight != nil:
            let weight = measure.weight!
            var total = ExactDecimal.zero, weights = ExactDecimal.zero
            for (value, row) in values {
                let cell = cell(weight, row)
                guard let share = cell.json, cell.hasValue else {
                    throw PivotError(.wrongType, at: "\(path).weight", row: origin(row), "A value of \(column) has no weight.")
                }
                let factor = try number(share, weight, row) * ExactDecimal(self.weight(row))
                guard !factor.isNegative else {
                    throw PivotError(.outsideDomain, at: "\(path).weight", row: origin(row), "The weight \(share) is negative.")
                }
                total = try total + number(value, column, row) * factor
                weights = weights + factor
            }
            guard !weights.isZero else { return (empty, false) }
            let mean = total.divided(by: weights, digits: definition.digits)
            return try (mean.value.json(at: path), mean.isRounded)
        default:
            let numbers = try values.map { try number($0, column, $1) }
            let counts = gathered == nil ? nil : values.map { weight($1) }
            guard let result = summary(measure.operation, of: Numbers(numbers, counts: counts)) else { return (empty, false) }
            return try (result.value.json(at: path), result.isRounded)
        }
    }

    /// The value of the row that comes first or last. A row without a value in the order comes after all others either way.
    private func end(of values: [(JSON, Int)], in order: [Definition.SortKey], isLast: Bool, of column: String, at path: String) throws -> JSON? {
        func isBefore(_ a: Int, _ b: Int) -> Bool? {
            for key in order {
                let x = cell(key.column, a), y = cell(key.column, b)
                if x.hasValue != y.hasValue { return x.hasValue }
                guard x.hasValue else { continue }
                if Self.precedes(x, y) { return key.isDescending == isLast }
                if Self.precedes(y, x) { return key.isDescending != isLast }
            }
            return nil
        }
        guard var best = values.first else { return nil }
        for value in values.dropFirst() where isBefore(value.1, best.1) == true { best = value }
        if let other = values.first(where: { $0.0 != best.0 && isBefore($0.1, best.1) == nil }) {
            throw PivotError(.contradiction, at: "\(path).order", row: origin(other.1),
                             "\(other.0) and \(best.0) share the \(isLast ? "last" : "first") place. Add a column to the order that tells them apart.")
        }
        return best.0
    }

    /// The operations that need nothing but numbers; nil without a result.
    private func summary(_ operation: Definition.Measure.Operation, of values: Numbers)
        -> (value: ExactDecimal, isRounded: Bool)? {
        guard !values.isEmpty else { return nil }
        switch operation {
        case .sum: return (values.total, false)
        case .mean: return values.total.divided(by: ExactDecimal(values.count), digits: definition.digits)
        case .median: return (values.sorted().quantile(ExactDecimal.half, .linear), false)
        case .quantile(let probability, let method):
            return (values.sorted().quantile(ExactDecimal(probability)!, method), false)
        case .variance(let spread):
            guard let ratio = values.variance(spread) else { return nil }
            return ratio.numerator.divided(by: ratio.denominator, digits: definition.digits)
        case .standardDeviation(let spread):
            guard let ratio = values.variance(spread) else { return nil }
            return ratio.numerator.squareRoot(over: ratio.denominator, digits: definition.digits)
        case .lowerWhisker(let reach, let method), .upperWhisker(let reach, let method):
            let sorted = values.sorted()
            let (first, third) = (sorted.quantile(ExactDecimal(25, exponent: -2), method), sorted.quantile(ExactDecimal(75, exponent: -2), method))
            let distance = (third - first) * ExactDecimal(reach)!
            if case .lowerWhisker = operation {
                let fence = first - distance
                return sorted.first(from: fence).map { ($0, false) }
            }
            let fence = third + distance
            return sorted.last(upTo: fence).map { ($0, false) }
        case .count, .countDistinct, .min, .max, .first, .last, .list: preconditionFailure("measured by the caller")
        }
    }

    // MARK: Values

    func exact(_ number: JSONNumber, _ path: String, _ row: Int?) throws -> ExactDecimal {
        guard let value = ExactDecimal(number) else {
            throw PivotError(.limitExceeded, at: path, row: row,
                             "A number has more than \(ExactDecimal.maximumDigits) digits.")
        }
        return value
    }

    func checkSize(_ count: Int) throws {
        guard count <= limits.resultRows else {
            throw PivotError(.limitExceeded, at: "result", "The result has more than \(limits.resultRows) rows.")
        }
    }

    func checkpoint(_ step: Int) throws {
        if step & 1023 == 0 { try Task.checkCancellation() }
    }

    /// Compares two numbers or two texts by Unicode scalars; nil for anything else.
    static func isLess(_ a: JSON, _ b: JSON) -> Bool? {
        if let x = a.numberValue, let y = b.numberValue { return x < y }
        if let x = a.stringValue, let y = b.stringValue { return x.unicodeScalars.lexicographicallyPrecedes(y.unicodeScalars) }
        return nil
    }

    static func precedes(_ a: Cell, _ b: Cell) -> Bool {
        if case .bin(let x) = a, case .bin(let y) = b { return x < y }
        guard let x = a.json, let y = b.json else { return false }
        func kind(_ value: JSON) -> Int { value.numberValue != nil ? 0 : value.stringValue != nil ? 1 : 2 }
        return isLess(x, y) ?? (kind(x) < kind(y))
    }

    static func meets(_ condition: Definition.Condition, at path: String, row: Int?,
                      _ cell: (_ column: String, _ path: String) throws -> Cell) throws -> Bool {
        switch condition {
        case .column(let column, let test): try meets(cell(column, "\(path).column"), test, at: path, row: row)
        case .not(let inner): try !meets(inner, at: "\(path).not", row: row, cell)
        case .any(let list):
            try list.enumerated().contains { try meets($1, at: "\(path).any[\($0)]", row: row, cell) }
        case .all(let list):
            try list.enumerated().allSatisfy { try meets($1, at: "\(path).all[\($0)]", row: row, cell) }
        }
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
        case .contains(let part, let ignoresCase):
            guard let value else { return false }
            guard let text = value.stringValue else {
                throw PivotError(.wrongType, at: path, row: row, "\(value) isn't a text.")
            }
            return ignoresCase ? text.simpleLowercase.hasScalars(of: part.simpleLowercase) : text.hasScalars(of: part)
        case .isPresent: return value != nil
        case .isMissing: return value == nil
        }
    }
}

extension PivotDefinition.Derivation {
    /// The columns it reads.
    package var inputs: [String] {
        switch operation {
        case .arithmetic(_, .column(let other)), .daysSince(.column(let other)): [column, other]
        case .join(let others, _): [column] + others
        case .bin, .datePart, .arithmetic, .absolute, .round, .daysSince, .recode, .number: [column]
        }
    }
}

extension PivotDefinition.Measure.Operation {
    package var order: [PivotDefinition.SortKey] {
        switch self {
        case .first(let order), .last(let order): order
        default: []
        }
    }
}

extension String {
    /// Every scalar replaced with its lowercase one, as databases do it. `lowercased()`
    /// also looks at the letters around, and can turn one scalar into two.
    package var simpleLowercase: String {
        var result = String.UnicodeScalarView()
        // Only İ has two, an i and a dot, and the i is its lowercase scalar.
        for scalar in unicodeScalars { result.append(scalar.properties.lowercaseMapping.unicodeScalars.first ?? scalar) }
        return String(result)
    }

    /// Whether the scalars of a text follow one another somewhere in this one. In UTF-8
    /// the bytes of one scalar never begin within another.
    fileprivate func hasScalars(of part: String) -> Bool { part.isEmpty || utf8.firstRange(of: part.utf8) != nil }
}
