// SPDX-License-Identifier: Apache-2.0
import JSON

/// The steps from `complete` on, which work on result rows.
extension Evaluation {
    func complete(_ table: inout Table) throws {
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
                    throw PivotError(.outsideDomain, at: "complete[\(index)]", row: stray.rows.first.map(origin),
                                     "\(stray.cells[position].json?.description ?? "A value") isn't in the declared domain of \(name).")
                }
                domains.append(domain + unplaced.filter { !known.contains($0) })
            } else if let scale = bins[name] {
                let positions = occurring.compactMap { if case .bin(let bin) = $0 { bin } else { nil } }
                let range = try scale.range(covering: positions, limit: limits.resultRows, at: "complete[\(index)]")
                domains.append(range.map { .bin($0) } + unplaced)
            } else if let part = periods[name] {
                guard let all = CalendarDate.periods(part, covering: occurring.compactMap(\.json), limit: limits.resultRows) else {
                    throw PivotError(.limitExceeded, at: "complete[\(index)]", "The periods between the first and the last exceed the limit.")
                }
                domains.append(all.map { .value($0) } + unplaced)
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

    /// Finds the column a step names in the result so far.
    func position(_ name: String, in table: Table, at path: String) throws -> Int {
        guard let position = table.position(name) else {
            throw PivotError(.unknownColumn, at: path, "The result has no column \(name).")
        }
        return position
    }

    /// Refuses a new column whose name would appear twice in the result.
    func claim(_ name: String, in table: Table, at path: String) throws {
        if table.columns.contains(where: { $0.name == name || outputNames($0.name).contains(name) }) {
            throw PivotError(.duplicateColumn, at: path, "Column \(name) already exists.")
        }
    }

    func pivot(_ pivot: Definition.Pivot, _ table: inout Table) throws {
        let keys = try pivot.rows.enumerated().map { try position($1, in: table, at: "pivot.rows[\($0)]") }
        let heading = try position(pivot.column, in: table, at: "pivot.column")
        let value = try position(pivot.value, in: table, at: "pivot.value")
        if bins[pivot.value] != nil { throw PivotError(.wrongType, at: "pivot.value", "\(pivot.value) is a bin.") }

        var headings = pivot.headings ?? []
        var places = Dictionary(uniqueKeysWithValues: headings.enumerated().map { ($1.value, $0) })
        var groups: [Group] = []
        var positions: [[Cell]: Int] = [:]
        // Which columns of a row are filled: a value can be missing and still be there.
        var filled: [Set<Int>] = []
        for (count, group) in table.groups.enumerated() {
            try checkpoint(count)
            let cell = group.cells[heading], row = group.rows.first.map(origin)
            guard let member = cell.json, cell.hasValue else {
                throw PivotError(.outsideDomain, at: "pivot.column", row: row, "A row has no value in \(pivot.column).")
            }
            if places[member] == nil {
                guard pivot.headings == nil else {
                    throw PivotError(.outsideDomain, at: "pivot.values", row: row, "\(member) isn't listed.")
                }
                places[member] = headings.count
                headings.append(.init(member, as: member.stringValue ?? member.description))
            }
            let place = places[member]!
            let key = keys.map { group.cells[$0] }
            if positions[key] == nil {
                positions[key] = groups.count
                groups.append(Group(cells: key, rows: []))
                filled.append([])
            }
            let position = positions[key]!
            guard filled[position].insert(place).inserted else {
                throw PivotError(.contradiction, at: "pivot", row: row,
                                 "Two rows have \(member) and the same values in rows. Group them first or add the column that tells them apart.")
            }
            let missing = keys.count + place + 1 - groups[position].cells.count
            if missing > 0 { groups[position].cells += Array(repeating: .missing, count: missing) }
            groups[position].cells[keys.count + place] = group.cells[value]
            groups[position].rows += group.rows
        }
        let (width, overflow) = groups.count.multipliedReportingOverflow(by: max(1, headings.count))
        guard !overflow, width <= limits.resultRows else {
            throw PivotError(.limitExceeded, at: "pivot", "The pivoted table has more than \(limits.resultRows) cells.")
        }
        for position in groups.indices {
            groups[position].cells += Array(repeating: .missing, count: keys.count + headings.count - groups[position].cells.count)
        }
        let base = table.columns[value]
        var pivoted = Table(columns: keys.map { table.columns[$0] }, groups: groups, topMembers: table.topMembers)
        for heading in headings {
            try claim(heading.name, in: pivoted, at: "pivot.values")
            pivoted.columns.append(PivotResult.Column(name: heading.name, role: .measure, unit: base.unit,
                                                      isAdditive: base.isAdditive, isRounded: base.isRounded))
        }
        table = pivoted
    }

    func calculate(_ index: Int, in table: inout Table) throws {
        let calculation = definition.calculate[index]
        let path = "calculate[\(index)]"
        try claim(calculation.name, in: table, at: "\(path).as")
        let column = try position(calculation.column, in: table, at: "\(path).column")
        let within = try calculation.within.map { try position($0, in: table, at: "\(path).within") }
        let base = table.columns[column]
        let addsUp = switch calculation.operation {
        case .share, .cumulative, .allocate(.units): true
        case .window(let window): window.function == .sum
        default: false
        }
        if addsUp, base.isAdditive == false {
            throw PivotError(.notAdditive, at: path,
                             "\(calculation.column) doesn't add up, so \(calculation.operation.name) of it means nothing.")
        }
        let values = try numbers(column, in: table, at: path)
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
        var isRounded = base.isRounded && calculation.operation != .rank
        func divide(_ value: ExactDecimal, by divisor: ExactDecimal) -> Cell {
            let quotient = value.divided(by: divisor, digits: definition.digits)
            isRounded = isRounded || quotient.isRounded
            return .value(quotient.value.json)
        }
        var other: [ExactDecimal?] = []
        switch calculation.operation {
        case .difference(.column(let name)), .ratio(.column(let name)):
            let position = try position(name, in: table, at: "\(path).to")
            other = try numbers(position, in: table, at: path)
            isRounded = isRounded || table.columns[position].isRounded
            if case .difference = calculation.operation, let unit = base.unit, let otherUnit = table.columns[position].unit, unit != otherUnit {
                throw PivotError(.contradiction, at: path, "\(calculation.column) is in \(unit) and \(name) in \(otherUnit).")
            }
        default: break
        }
        for partition in members {
            try Task.checkCancellation()
            // Sorting is only worth it where a step looks at the order.
            func sequence() throws -> [Int] { try ordered(partition, by: calculation.order, in: table, at: "\(path).order") }
            switch calculation.operation {
            case .share:
                let total = partition.compactMap { values[$0] }.total
                guard !total.isZero else { continue }
                for row in partition { if let value = values[row] { output[row] = divide(value, by: total) } }
            case .cumulative:
                var total = ExactDecimal.zero
                for row in try sequence() {
                    guard let value = values[row] else { continue }
                    total = total + value
                    output[row] = .value(total.json)
                }
            case .difference(let reference), .ratio(let reference):
                let isRatio = if case .ratio = calculation.operation { true } else { false }
                func compare(_ row: Int, _ base: ExactDecimal?) {
                    guard let value = values[row], let base, !(isRatio && base.isZero) else { return }
                    output[row] = isRatio ? divide(value, by: base) : .value((value - base).json)
                }
                switch reference {
                case .column: for row in partition { compare(row, other[row]) }
                case .previous(let count):
                    let rows = try sequence()
                    for (place, row) in rows.enumerated() where place >= count { compare(row, values[rows[place - count]]) }
                case .first:
                    let rows = try sequence()
                    for row in rows { compare(row, values[rows[0]]) }
                case .row(let condition):
                    let matches = try partition.filter { try meets(condition, table, $0, at: "\(path).to.row") }
                    guard matches.count < 2 else {
                        throw PivotError(.contradiction, at: "\(path).to.row", row: table.groups[matches[1]].rows.first.map(origin),
                                         "Several rows of a partition meet the condition.")
                    }
                    if let match = matches.first { for row in partition { compare(row, values[match]) } }
                }
            case .rank:
                let present = partition.compactMap { row in values[row].map { (row, $0) } }.sorted { $1.1 < $0.1 }
                var rank = 1
                for (position, (row, value)) in present.enumerated() {
                    if position > 0, value < present[position - 1].1 { rank = position + 1 }
                    output[row] = .value(.number(JSONNumber(integer: rank)))
                }
            case .window(let window):
                let rows = try sequence()
                let windows = try moving(window, over: rows.map { values[$0] })
                for (row, result) in zip(rows, windows) {
                    guard let result else { continue }
                    output[row] = .value(result.value.json)
                    isRounded = isRounded || result.isRounded
                }
            case .normalize(let normalization):
                let present = partition.compactMap { values[$0] }
                guard let first = present.first else { continue }
                var zero = ExactDecimal.zero, span: ExactDecimal
                switch normalization {
                case .minMax:
                    zero = present.reduce(first) { $1 < $0 ? $1 : $0 }
                    span = present.reduce(first) { $0 < $1 ? $1 : $0 } - zero
                case .largest:
                    span = present.reduce(first) { $0 < $1 ? $1 : $0 }
                    guard !span.isNegative else { continue }
                case .zScore(let spread):
                    guard let variance = present.variance(spread), !variance.numerator.isZero else { continue }
                    // (x − mean) / s = (n x − Σx) / √(n² s²). The root is taken once, with digits to spare.
                    let count = ExactDecimal(present.count), total = present.total
                    let root = (count * count * variance.numerator).squareRoot(over: variance.denominator, digits: definition.digits + 10)
                    isRounded = isRounded || root.isRounded
                    for row in partition { if let value = values[row] { output[row] = divide(count * value - total, by: root.value) } }
                    continue
                case .domains(let domains):
                    let key = within.map { table.groups[partition[0]].cells[$0] }
                    guard let domain = domains.first(where: { $0.partition.map { Cell.value($0) } == key }) else {
                        throw PivotError(.outsideDomain, at: "\(path).domains", row: table.groups[partition[0]].rows.first.map(origin),
                                         "No domain is declared for \(key.map { $0.json?.description ?? "no value" }.joined(separator: ", ")).")
                    }
                    zero = try exact(domain.zero, "\(path).domains", nil)
                    let one = try exact(domain.one, "\(path).domains", nil)
                    span = one - zero
                    let (low, high) = zero < one ? (zero, one) : (one, zero)
                    if let stray = partition.first(where: { values[$0].map { $0 < low || high < $0 } ?? false }) {
                        throw PivotError(.outsideDomain, at: "\(path).domains", row: table.groups[stray].rows.first.map(origin),
                                         "\(values[stray]!.json) lies outside the declared domain.")
                    }
                }
                guard !span.isZero else { continue }
                for row in partition { if let value = values[row] { output[row] = divide(value - zero, by: span) } }
            case .allocate(let allocation):
                if let row = partition.first(where: { values[$0]?.isNegative ?? false }) {
                    throw PivotError(.outsideDomain, at: path, row: table.groups[row].rows.first.map(origin),
                                     "\(values[row]!.json) is negative and can't be shown in units.")
                }
                let present = partition.compactMap { row in values[row].map { (row, $0) } }
                for (row, units, isExact) in try allocate(allocation, present, in: table, at: path) {
                    output[row] = .value(units.json)
                    isRounded = isRounded || !isExact
                }
            }
        }
        for row in output.indices { table.groups[row].cells.append(output[row]) }
        let isAdditive: Bool? = switch calculation.operation {
        case .share: calculation.within.isEmpty ? base.isAdditive : false
        case .allocate: true
        default: false
        }
        let keepsUnit = switch calculation.operation {
        case .cumulative, .difference: true
        case .window(let window): window.function != .count
        case .share, .rank, .ratio, .normalize, .allocate: false
        }
        table.columns.append(PivotResult.Column(name: calculation.name, role: .measure, unit: keepsUnit ? base.unit : nil,
                                                isAdditive: isAdditive, isRounded: isRounded))
    }

    /// A column as numbers, nil where there is no value.
    func numbers(_ column: Int, in table: Table, at path: String) throws -> [ExactDecimal?] {
        try table.groups.map { group in
            let cell = group.cells[column]
            guard cell.hasValue else { return nil }
            guard let number = cell.json?.numberValue else {
                throw PivotError(.wrongType, at: path, row: group.rows.first.map(origin), "\(table.columns[column].name) has to hold numbers.")
            }
            return try exact(number, path, group.rows.first.map(origin))
        }
    }

    private func moving(_ window: Definition.Calculation.Window, over values: [ExactDecimal?]) throws
        -> [(value: ExactDecimal, isRounded: Bool)?] {
        // Sums are carried along; they are exact, so nothing drifts.
        var sum = ExactDecimal.zero, count = 0
        var entered = 0, left = 0
        return try values.indices.map { row in
            try checkpoint(row)
            let from = max(0, row - window.preceding), through = min(values.count - 1, row + window.following)
            while entered <= through {
                if let value = values[entered] { (sum, count) = (sum + value, count + 1) }
                entered += 1
            }
            while left < from {
                if let value = values[left] { (sum, count) = (sum - value, count - 1) }
                left += 1
            }
            guard window.allowsPartial || count == window.preceding + window.following + 1 else { return nil }
            if window.function == .count { return (ExactDecimal(count), false) }
            guard count > 0 else { return nil }
            switch window.function {
            case .count, .sum: return (sum, false)
            case .mean: return sum.divided(by: ExactDecimal(count), digits: definition.digits)
            case .min, .max, .median:
                let sorted = values[from...through].compactMap { $0 }.sorted(by: <)
                return switch window.function {
                case .min: (sorted[0], false)
                case .max: (sorted[sorted.count - 1], false)
                default: (sorted.quantile(.half, .linear), false)
                }
            }
        }
    }

    private func allocate(_ allocation: Definition.Calculation.Allocation, _ values: [(row: Int, value: ExactDecimal)],
                          in table: Table, at path: String) throws -> [(row: Int, units: ExactDecimal, isExact: Bool)] {
        switch allocation {
        case .units(let units):
            let total = values.map(\.value).total
            guard !total.isZero else { return [] }
            var shares = values.map { row, value in
                let due = value * ExactDecimal(units)
                let whole = due.flooredQuotient(by: total)
                return (row: row, units: whole, rest: due - whole * total)
            }
            let isExact = shares.map(\.rest.isZero)
            let open = (ExactDecimal(units) - shares.map(\.units).total).integer!
            // Swift's sort is stable, but only the comparison of offsets says so.
            let ranked = shares.indices.sorted { a, b in
                shares[b].rest < shares[a].rest || (a < b && !(shares[a].rest < shares[b].rest))
            }
            for index in ranked.prefix(open) { shares[index].units = shares[index].units + ExactDecimal(1) }
            return zip(shares, isExact).map { ($0.row, $0.units, $1) }
        case .unitSize(let size, let rounding):
            let size = try exact(size, "\(path).unitSize", nil)
            return try values.map { row, value in
                let whole = value.flooredQuotient(by: size)
                let rest = value - whole * size
                if rest.isZero { return (row, whole, true) }
                let next = whole + ExactDecimal(1)
                switch rounding {
                case .down: return (row, whole, false)
                case .up: return (row, next, false)
                case .nearest:
                    let twice = rest + rest
                    let isEven = (whole.integer ?? 0) % 2 == 0
                    return (row, twice < size || (!(size < twice) && isEven) ? whole : next, false)
                case .exact:
                    throw PivotError(.outsideDomain, at: "\(path).rounding", row: table.groups[row].rows.first.map(origin),
                                     "\(value.json) isn't a whole number of units.")
                }
            }
        }
    }

    /// The rows become the steps the value took.
    func sequence(_ sequence: Definition.LevelSequence, _ table: inout Table) throws {
        let column = try position(sequence.column, in: table, at: "sequence.column")
        let within = try sequence.within.enumerated().map { try position($1, in: table, at: "sequence.within[\($0)]") }
        let values = try numbers(column, in: table, at: "sequence")
        let step = try exact(sequence.step, "sequence.step", nil)
        let start = try sequence.start.map { try exact($0, "sequence.start", nil) }
        let turn = step * ExactDecimal(sequence.reversal)

        var partitions: [[Cell]: [Int]] = [:]
        var keys: [[Cell]] = []
        for (row, group) in table.groups.enumerated() {
            let key = within.map { group.cells[$0] }
            if partitions[key] == nil { keys.append(key) }
            partitions[key, default: []].append(row)
        }
        var groups: [Group] = []
        for key in keys {
            var level = start
            var isRising: Bool?
            var index = 0
            for row in try ordered(partitions[key]!, by: sequence.order, in: table, at: "sequence.order") {
                guard let value = values[row] else { continue }
                guard var close = level else {
                    level = value
                    continue
                }
                // Refuse a long way before taking its steps one by one.
                let distance = value < close ? close - value : value - close
                let (size, overflow) = groups.count.addingReportingOverflow(distance.flooredQuotient(by: step).integer ?? .max)
                try checkSize(overflow ? .max : size)
                while true {
                    let open: ExactDecimal
                    if isRising != false, !(value < close + step) {
                        (open, close, isRising) = (close, close + step, true)
                    } else if isRising != true, !(close - step < value) {
                        (open, close, isRising) = (close, close - step, false)
                    } else if isRising == true, !(close - turn < value) {
                        (open, close, isRising) = (close - turn + step, close - turn, false)
                    } else if isRising == false, !(value < close + turn) {
                        (open, close, isRising) = (close + turn - step, close + turn, true)
                    } else {
                        break
                    }
                    groups.append(Group(cells: key + [.value(.number(JSONNumber(integer: index))), .value(open.json), .value(close.json)],
                                        rows: table.groups[row].rows))
                    index += 1
                    try checkpoint(groups.count)
                }
                level = close
            }
        }
        let base = table.columns[column]
        var steps = Table(columns: within.map { table.columns[$0] }, groups: groups)
        for (name, path, role) in [(sequence.index, "index", PivotResult.Column.Role.dimension), (sequence.open, "open", .measure),
                                   (sequence.close, "close", .measure)] {
            try claim(name, in: steps, at: "sequence.\(path)")
            steps.columns.append(PivotResult.Column(name: name, role: role, unit: role == .measure ? base.unit : nil,
                                                    isAdditive: false, isRounded: role == .measure && base.isRounded))
        }
        table = steps
    }

    func expand(_ expansion: Definition.Expansion, _ table: inout Table) throws {
        let column = try position(expansion.column, in: table, at: "expand.by")
        let within = try expansion.within?.enumerated().map { try position($1, in: table, at: "expand.within[\($0)]") }
        var next: [[Cell]: Int] = [:]
        var groups: [Group] = []
        for (group, count) in zip(table.groups, try numbers(column, in: table, at: "expand")) {
            // Without a value there is nothing to repeat, as with 0.
            guard let count else { continue }
            guard let count = count.integer, count >= 0 else {
                throw PivotError(.wrongType, at: "expand.by", row: group.rows.first.map(origin),
                                 "\(count.json) isn't a whole number of repetitions.")
            }
            let (size, overflow) = groups.count.addingReportingOverflow(count)
            try checkSize(overflow ? .max : size)
            try Task.checkCancellation()
            let key = within?.map { group.cells[$0] }
            let first = key.flatMap { next[$0] } ?? 0
            for position in first..<(first + count) {
                var cells = group.cells
                func append(_ value: Int) { cells.append(.value(.number(JSONNumber(integer: value)))) }
                append(position)
                if let grid = expansion.grid {
                    append(position / grid.columns)
                    append(position % grid.columns)
                }
                groups.append(Group(cells: cells, rows: group.rows))
            }
            if let key { next[key] = first + count }
        }
        table.groups = groups
        // Every value now stands there several times.
        for index in table.columns.indices { table.columns[index].isAdditive = false }
        var names = [(expansion.position, "position")]
        if let grid = expansion.grid { names += [(grid.row, "grid.row"), (grid.column, "grid.column")] }
        for (name, path) in names {
            try claim(name, in: table, at: "expand.\(path)")
            table.columns.append(PivotResult.Column(name: name, role: .dimension, unit: nil, isAdditive: false, isRounded: false))
        }
    }

    func meets(_ condition: Definition.Condition, _ table: Table, _ row: Int, at path: String) throws -> Bool {
        let group = table.groups[row]
        return try Self.meets(condition, at: path, row: group.rows.first.map(origin)) { column, path in
            try group.cells[position(column, in: table, at: path)]
        }
    }

    func filterGroups(_ table: inout Table) throws {
        for (index, condition) in definition.having.enumerated() {
            table.groups = try table.groups.indices.filter { try meets(condition, table, $0, at: "having[\(index)]") }
                .map { table.groups[$0] }
        }
    }

    func sort(_ table: inout Table) throws {
        guard !definition.sort.isEmpty else { return }
        let order = try ordered(Array(table.groups.indices), by: definition.sort, in: table, at: "sort")
        table.groups = order.map { table.groups[$0] }
    }

    func ordered(_ rows: [Int], by keys: [Definition.SortKey], in table: Table, at path: String) throws -> [Int] {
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

    /// The source rows behind a group, once each and in their order.
    private func sourceRows(of group: Group) -> [Int] {
        if definition.unpivot == nil, definition.pivot == nil { return group.rows }
        return Set(group.rows.map(origin)).sorted()
    }

    func result(_ table: Table, filtered: Int, outside: Int) throws -> PivotResult {
        try checkSize(table.groups.count)
        var columns: [PivotResult.Column] = []
        for column in table.columns {
            for name in outputNames(column.name) {
                var output = column
                output.name = name
                columns.append(output)
            }
        }
        var rows = table.groups.map { group in
            PivotResult.Row(values: zip(table.columns, group.cells).flatMap { column, cell -> [JSON?] in
                guard let scale = bins[column.name] else { return [cell.json] }
                guard case .bin(let position) = cell else { return [cell.json, cell.json] }
                let edges = scale.edges(of: position)
                return [edges.lower, edges.upper]
            }, sourceRows: sourceRows(of: group))
        }
        if !definition.output.isEmpty {
            let positions = try definition.output.enumerated().map { index, output in
                guard let position = columns.firstIndex(where: { $0.name == output.column }) else {
                    throw PivotError(.unknownColumn, at: "output[\(index)]", "The result has no column \(output.column).")
                }
                return position
            }
            for index in rows.indices { rows[index].values = positions.map { [values = rows[index].values] in values[$0] } }
            columns = zip(positions, definition.output).map { position, output in
                var column = columns[position]
                column.name = output.name
                return column
            }
            guard Set(columns.map(\.name)).count == columns.count else {
                throw PivotError(.duplicateColumn, at: "output", "Two columns would have the same name.")
            }
        }
        return PivotResult(columns: columns, rows: rows, filteredRows: filtered, rowsOutsideBins: outside)
    }
}
