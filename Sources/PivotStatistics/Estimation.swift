// SPDX-License-Identifier: Apache-2.0
import Foundation
import JSON
import Pivot

extension StatisticsDefinition {
    /// Estimates in memory. Checks for task cancellation.
    ///
    /// To estimate from an evaluated table, make a `PivotSource` of the
    /// `PivotResult` and lead back with `tracing(through:)`.
    public func evaluate(_ source: PivotSource, limits: PivotLimits = PivotLimits()) throws -> StatisticsResult {
        var estimation = try Estimation(definition: self, source: source, limits: limits)
        return try estimation.run()
    }
}

/// The rows with the same values in `within`.
private struct Group {
    var key: [JSON?]
    var rows: [Int]
}

/// A row while estimating: the group's key comes in front of it.
private struct Line {
    var group: Int
    var values: [JSON?]
    var rows: [Int]
}

private struct Estimation {
    typealias Definition = StatisticsDefinition

    let definition: Definition
    let source: PivotSource
    let limits: PivotLimits
    private var facts: [String: PivotSource.Column] = [:]
    private var groups: [Group] = []
    private var lines: [Line] = []
    /// What was fitted to each group, in the order of `groups`.
    private var fits: [[JSON?]] = []
    private var omitted: Set<Int> = []

    init(definition: Definition, source: PivotSource, limits: PivotLimits) throws {
        self.definition = definition
        self.source = source
        self.limits = limits
        for column in source.columns {
            guard facts.updateValue(column, forKey: column.name) == nil else {
                throw PivotError(.duplicateColumn, at: "columns", "Column \(column.name) is declared twice.")
            }
        }
    }

    mutating func run() throws -> StatisticsResult {
        guard source.rows.count <= limits.sourceRows else {
            throw PivotError(.limitExceeded, at: "rows", "The source has more than \(limits.sourceRows) rows.")
        }
        guard (1...17).contains(definition.digits) else {
            throw PivotError(.contradiction, at: "digits", "digits has to be between 1 and 17.")
        }
        try checkColumns()
        split()
        switch definition.operation {
        case .density(let density): return try estimate(density)
        case .jointDensity(let density): return try estimate(density)
        case .interval(let interval): return try estimate(interval)
        case .regression(let regression): return try estimate(regression)
        case .loess(let loess): return try estimate(loess)
        case .histogram(let histogram): return try estimate(histogram)
        case .roc(let roc): return try estimate(roc)
        case .quantile(let pairs): return try estimate(pairs)
        case .correlation(let correlation): return try estimate(correlation)
        case .sampling(let sampling): return try estimate(sampling)
        }
    }

    // MARK: Reading

    /// A misspelt column would otherwise look like missing values.
    private func checkColumns() throws {
        guard !source.rows.isEmpty else { return }
        var present = Set(facts.keys)
        for row in source.rows { for member in row { present.insert(member.key.string) } }
        var named = definition.within.enumerated().map { ($1, "within[\($0)]") }
        switch definition.operation {
        case .density(let density): named += [(density.column, "column")] + (density.weight.map { [($0, "weight")] } ?? [])
        case .jointDensity(let density):
            named += [(density.x, "x"), (density.y, "y")] + (density.weight.map { [($0, "weight")] } ?? [])
        case .interval(let interval): named.append((interval.column, "column"))
        case .regression(let regression): named += [(regression.x, "x"), (regression.y, "y")]
        case .loess(let loess): named += [(loess.x, "x"), (loess.y, "y")]
        case .histogram(let histogram): named.append((histogram.column, "column"))
        case .roc(let roc): named += [(roc.score, "score"), (roc.label, "label")]
        case .quantile(let pairs):
            named.append((pairs.column, "column"))
            if case .column(let name) = pairs.reference { named.append((name, "against.column")) }
        case .correlation(let correlation): named += correlation.columns.enumerated().map { ($1, "columns[\($0)]") }
        case .sampling(let sampling): named.append((sampling.column, "column"))
        }
        for (name, path) in named where !present.contains(name) {
            throw PivotError(.unknownColumn, at: path, "The source has no column \(name).")
        }
    }

    private mutating func split() {
        guard !definition.within.isEmpty else {
            groups = [Group(key: [], rows: Array(source.rows.indices))]
            return
        }
        var positions: [[JSON?]: Int] = [:]
        for (row, object) in source.rows.enumerated() {
            let key = definition.within.map { object[$0] }
            if let position = positions[key] {
                groups[position].rows.append(row)
            } else {
                positions[key] = groups.count
                groups.append(Group(key: key, rows: [row]))
            }
        }
    }

    private func number(_ column: String, _ row: Int, at path: String) throws -> Double? {
        guard let value = source.rows[row][column], !value.isNull else { return nil }
        guard let number = value.numberValue, let double = try? number.doubleValue(policy: .rounded) else {
            throw PivotError(.wrongType, at: path, row: row, "\(column) has to hold numbers, not \(value).")
        }
        return double
    }

    /// The values of `columns` in the rows that have all of them.
    private mutating func read(_ columns: [(name: String, path: String)], _ group: Group) throws -> (values: [[Double]], rows: [Int]) {
        var values = [[Double]](repeating: [], count: columns.count)
        var rows: [Int] = []
        for row in group.rows {
            if row & 1023 == 0 { try Task.checkCancellation() }
            var numbers: [Double] = []
            for (name, path) in columns { if let number = try number(name, row, at: path) { numbers.append(number) } }
            guard numbers.count == columns.count else {
                omitted.insert(row)
                continue
            }
            for (column, number) in numbers.enumerated() { values[column].append(number) }
            rows.append(row)
        }
        return (values, rows)
    }

    private func weights(_ values: [Double]?, _ rows: [Int]) throws -> [Double]? {
        guard let values else { return nil }
        if let stray = values.firstIndex(where: { $0 < 0 }) {
            throw PivotError(.outsideDomain, at: "weight", row: rows[stray], "The weight \(values[stray]) is negative.")
        }
        return values
    }

    private func constant(_ number: JSONNumber, at path: String) throws -> Double {
        guard let value = try? number.doubleValue(policy: .rounded) else {
            throw PivotError(.limitExceeded, at: path, "\(number) is too large.")
        }
        return value
    }

    private func positive(_ number: JSONNumber, at path: String) throws -> Double {
        let value = try constant(number, at: path)
        guard value > 0 else { throw PivotError(.contradiction, at: path, "It has to be positive.") }
        return value
    }

    private func level(_ number: JSONNumber) throws -> Double {
        let level = try constant(number, at: "level")
        guard level > 0, level < 1 else {
            throw PivotError(.contradiction, at: "level", "The level has to lie between 0 and 1, such as 0.95.")
        }
        return level
    }

    private func count(_ count: Int, atLeast least: Int = 1, at path: String) throws -> Int {
        guard count >= least else { throw PivotError(.contradiction, at: path, "It has to be at least \(least).") }
        return count
    }

    private func tooFew(_ group: Group, _ need: String) -> PivotError {
        let name = zip(definition.within, group.key).map { "\($0) \($1.map(\.description) ?? "without a value")" }.joined(separator: ", ")
        return PivotError(.tooFewValues, at: definition.within.isEmpty ? "rows" : "within", row: group.rows.first,
                          "\(name.isEmpty ? "The method" : "The group with \(name)") needs \(need).")
    }

    // MARK: Writing

    private func json(_ value: Double) throws -> JSON {
        guard value.isFinite else {
            throw PivotError(.limitExceeded, at: "digits", "A result is too large for a floating-point number.")
        }
        return try .number(value, digits: definition.digits)
    }

    private func reserve(_ rows: Int...) throws {
        var size = lines.count
        var product = 1
        var isTooLarge = false
        for factor in rows {
            let (next, overflow) = product.multipliedReportingOverflow(by: factor)
            (product, isTooLarge) = (next, isTooLarge || overflow)
        }
        let (sum, overflow) = size.addingReportingOverflow(product)
        size = sum
        guard !isTooLarge, !overflow, size <= limits.resultRows else {
            throw PivotError(.limitExceeded, at: "result", "The result has more than \(limits.resultRows) rows.")
        }
    }

    /// Names, units and roles for the result. A column without a role in the
    /// source's units, such as a density, has none.
    private func column(_ name: String, _ role: PivotResult.Column.Role = .measure, unit: String? = nil, isRounded: Bool = true)
        -> PivotResult.Column {
        PivotResult.Column(name: name, role: role, unit: unit, isAdditive: false, isRounded: isRounded)
    }

    private func finish(_ columns: [PivotResult.Column], fitted: [PivotResult.Column], method: String) throws -> StatisticsResult {
        let keys = definition.within.map { column($0, .dimension, unit: facts[$0]?.unit, isRounded: false) }
        func check(_ columns: [PivotResult.Column]) throws {
            var names: Set<String> = []
            for column in columns where !names.insert(column.name).inserted {
                throw PivotError(.duplicateColumn, at: "within", "The result has a column \(column.name) of its own. Rename the one in within.")
            }
        }
        var table = PivotResult(columns: keys + columns, rows: lines.map { line in
            PivotResult.Row(values: groups[line.group].key + line.values, sourceRows: line.rows)
        }, filteredRows: 0, rowsOutsideBins: 0)
        try check(table.columns)
        if !definition.output.isEmpty {
            let positions = try definition.output.enumerated().map { index, output in
                guard let position = table.columns.firstIndex(where: { $0.name == output.column }) else {
                    throw PivotError(.unknownColumn, at: "output[\(index)]", "The result has no column \(output.column).")
                }
                return position
            }
            table.columns = zip(positions, definition.output).map { position, output in
                var column = table.columns[position]
                column.name = output.name
                return column
            }
            guard Set(table.columns.map(\.name)).count == positions.count else {
                throw PivotError(.duplicateColumn, at: "output", "Two columns would have the same name.")
            }
            for row in table.rows.indices { table.rows[row].values = positions.map { [values = table.rows[row].values] in values[$0] } }
        }
        let summary = PivotResult(columns: keys + fitted, rows: zip(groups, fits).map { group, fit in
            PivotResult.Row(values: group.key + fit, sourceRows: group.rows)
        }, filteredRows: 0, rowsOutsideBins: 0)
        try check(summary.columns)
        return StatisticsResult(table: table, groups: summary, method: method, rowsWithoutValue: omitted.count)
    }

    private var countColumn: PivotResult.Column {
        PivotResult.Column(name: "count", role: .measure, unit: nil, isAdditive: true, isRounded: false)
    }

    private func integer(_ value: Int) -> JSON { .number(JSONNumber(integer: value)) }

    /// `count` equally spaced places, of which the last is exactly `to`.
    private func places(_ count: Int, from: Double, to: Double) -> [Double] {
        guard count > 1 else { return [from] }
        let last = count - 1
        return (0..<count).map { (place: Int) -> Double in
            guard place < last else { return to }
            let share = Double(place) / Double(last)
            return from + (to - from) * share
        }
    }

    // MARK: Density

    private mutating func estimate(_ density: Definition.Density) throws -> StatisticsResult {
        let points = try count(density.points, atLeast: 2, at: "points")
        let unit = facts[density.column]?.unit
        if density.weight != nil {
            guard case .fixed = density.bandwidth else {
                throw PivotError(.contradiction, at: "bandwidth", "With weights the bandwidth has to be a number.")
            }
        }
        var samples: [(sample: Sample, rows: [Int], width: Double)] = []
        for group in groups {
            let (values, rows) = try read([(density.column, "column")] + (density.weight.map { [($0, "weight")] } ?? []), group)
            let sample = try Sample(values: values[0], weights: weights(density.weight == nil ? nil : values[1], rows))
            guard sample.total > 0 else { throw tooFew(group, "at least one value") }
            let width: Double
            switch density.bandwidth {
            case .fixed(let number): width = try positive(number, at: "bandwidth")
            case .silverman, .scott:
                guard sample.values.count > 1, Set(sample.values).count > 1 else { throw tooFew(group, "two different values") }
                let sorted = sample.values.sorted()
                let middle = (quantile(sorted, 0.75, .linear) - quantile(sorted, 0.25, .linear)) / 1.34
                // The middle half can be one value; the standard deviation can't be 0 here.
                let scale = middle > 0 ? min(sample.standardDeviation, middle) : sample.standardDeviation
                width = (density.bandwidth == .scott ? 1.06 : 0.9) * scale * pow(Double(sample.values.count), -0.2)
            }
            var fit = try [integer(sample.values.count), json(width)]
            if density.comparesWithNormal {
                guard Set(sample.values).count > 1 else { throw tooFew(group, "two different values") }
                fit += try [json(sample.mean), json(sample.standardDeviation)]
            }
            fits.append(fit)
            samples.append((sample, rows, width))
        }
        let from = try density.from.map { try constant($0, at: "from") } ?? samples.map { $0.sample.values.min()! - 3 * $0.width }.min() ?? 0
        let to = try density.to.map { try constant($0, at: "to") } ?? samples.map { $0.sample.values.max()! + 3 * $0.width }.max() ?? 1
        guard from < to else { throw PivotError(.contradiction, at: "from", "from has to be less than to.") }
        try reserve(points, samples.count)
        for (group, (sample, rows, width)) in samples.enumerated() {
            let (mean, deviation) = density.comparesWithNormal ? (sample.mean, sample.standardDeviation) : (0, 1)
            for x in places(points, from: from, to: to) {
                try Task.checkCancellation()
                var height = 0.0
                for (index, value) in sample.values.enumerated() {
                    height += Normal.density((x - value) / width) * (sample.weights?[index] ?? 1)
                }
                var values = try [json(x), json(height / (sample.total * width))]
                if density.comparesWithNormal { try values.append(json(Normal.density((x - mean) / deviation) / deviation)) }
                lines.append(Line(group: group, values: values, rows: rows))
            }
        }
        let width = switch density.bandwidth {
        case .fixed(let number): "bandwidth \(JSON.number(number).description)"
        case .silverman: "bandwidth by Silverman's rule"
        case .scott: "bandwidth by Scott's rule"
        }
        let perUnit = unit.map { "1/\($0)" }
        var columns = [column("x", .dimension, unit: unit), column("density", unit: perUnit)]
        var fitted = [countColumn, column("bandwidth", unit: unit)]
        if density.comparesWithNormal {
            columns.append(column("reference", unit: perUnit))
            fitted += [column("mean", unit: unit), column("standard-deviation", unit: unit)]
        }
        return try finish(columns, fitted: fitted, method: "Gaussian kernel density, \(width)"
            + (density.weight.map { ", weighted by \($0)" } ?? "")
            + (density.comparesWithNormal ? "; reference: normal distribution with the mean and sample standard deviation" : ""))
    }

    private mutating func estimate(_ density: Definition.JointDensity) throws -> StatisticsResult {
        let points = try count(density.points, atLeast: 2, at: "points")
        var samples: [(x: Sample, y: Sample, rows: [Int], widths: (x: Double, y: Double))] = []
        for group in groups {
            let (values, rows) = try read(
                [(density.x, "x"), (density.y, "y")] + (density.weight.map { [($0, "weight")] } ?? []), group)
            let weights = try weights(density.weight == nil ? nil : values[2], rows)
            let (x, y) = (Sample(values: values[0], weights: weights), Sample(values: values[1], weights: weights))
            guard x.total > 0 else { throw tooFew(group, "at least one row with both values") }
            let widths: (x: Double, y: Double)
            switch density.bandwidth {
            case .fixed(let first, let second):
                widths = try (positive(first, at: "bandwidth.x"), positive(second, at: "bandwidth.y"))
            case .scott:
                let factor = pow(x.effectiveCount, -1.0 / 6)
                widths = (x.standardDeviation * factor, y.standardDeviation * factor)
                guard widths.x > 0, widths.y > 0, widths.x.isFinite, widths.y.isFinite else {
                    throw tooFew(group, "two different values in each column")
                }
            }
            try fits.append([integer(rows.count), json(widths.x), json(widths.y)])
            samples.append((x, y, rows, widths))
        }
        try reserve(points, points, samples.count)
        func range(_ ends: [(low: Double, high: Double)]) -> [Double] {
            places(points, from: ends.map(\.low).min() ?? 0, to: ends.map(\.high).max() ?? 1)
        }
        let across = range(samples.map { ($0.x.values.min()! - 3 * $0.widths.x, $0.x.values.max()! + 3 * $0.widths.x) })
        let up = range(samples.map { ($0.y.values.min()! - 3 * $0.widths.y, $0.y.values.max()! + 3 * $0.widths.y) })
        for (group, (x, y, rows, widths)) in samples.enumerated() {
            // The kernel is a product, so each side is computed once.
            let side = across.map { place in x.values.map { Normal.density((place - $0) / widths.x) } }
            for place in up {
                let other = y.values.indices.map { Normal.density((place - y.values[$0]) / widths.y) * (y.weights?[$0] ?? 1) }
                for (column, kernel) in side.enumerated() {
                    try Task.checkCancellation()
                    var height = 0.0
                    for index in kernel.indices { height += kernel[index] * other[index] }
                    try lines.append(Line(group: group, values: [json(across[column]), json(place), json(height / (x.total * widths.x * widths.y))],
                                          rows: rows))
                }
            }
        }
        let width = switch density.bandwidth {
        case .fixed(let x, let y): "bandwidths \(JSON.number(x).description) and \(JSON.number(y).description)"
        case .scott: "bandwidths by Scott's rule"
        }
        return try finish(
            [column("x", .dimension, unit: facts[density.x]?.unit), column("y", .dimension, unit: facts[density.y]?.unit), column("density")],
            fitted: [countColumn, column("bandwidth-x", unit: facts[density.x]?.unit), column("bandwidth-y", unit: facts[density.y]?.unit)],
            method: "Gaussian kernel density in two dimensions, \(width)" + (density.weight.map { ", weighted by \($0)" } ?? ""))
    }

    // MARK: Interval

    private mutating func estimate(_ interval: Definition.Interval) throws -> StatisticsResult {
        let level = try level(interval.level)
        let percent = "\(try JSON.number(level * 100, digits: 10).description) %"
        var random = SeededRandom(seed: 0)
        if case .meanBootstrap(let resamples, let seed) = interval.method {
            _ = try count(resamples, at: "resamples")
            random = SeededRandom(seed: seed)
        }
        if case .medianBootstrap(let resamples, let seed) = interval.method {
            _ = try count(resamples, at: "resamples")
            random = SeededRandom(seed: seed)
        }
        try reserve(groups.count)
        for (index, group) in groups.enumerated() {
            try Task.checkCancellation()
            var values: [Double] = [], rows: [Int] = []
            if interval.method == .proportionWilson {
                for row in group.rows {
                    guard let value = source.rows[row][interval.column], !value.isNull else {
                        omitted.insert(row)
                        continue
                    }
                    if let flag = value.booleanValue { values.append(flag ? 1 : 0) }
                    else if value == 0 || value == 1 { values.append(value == 1 ? 1 : 0) }
                    else { throw PivotError(.wrongType, at: "column", row: row, "A proportion needs 0, 1, true or false, not \(value).") }
                    rows.append(row)
                }
            } else {
                let read = try read([(interval.column, "column")], group)
                (values, rows) = (read.values[0], read.rows)
            }
            let sample = Sample(values: values), n = Double(values.count)
            let estimate: Double, lower: Double, upper: Double
            switch interval.method {
            case .meanT, .predictionT:
                guard values.count > 1 else { throw tooFew(group, "at least two values") }
                let error = sample.standardDeviation * (1 / n + (interval.method == .predictionT ? 1 : 0)).squareRoot()
                let margin = StudentT.critical(level: level, degreesOfFreedom: n - 1) * error
                (estimate, lower, upper) = (sample.mean, sample.mean - margin, sample.mean + margin)
            case .meanBootstrap(let resamples, _), .medianBootstrap(let resamples, _):
                guard !values.isEmpty else { throw tooFew(group, "at least one value") }
                let isMean = if case .meanBootstrap = interval.method { true } else { false }
                func statistic(_ values: [Double]) -> Double {
                    isMean ? Sample(values: values).mean : quantile(values.sorted(), 0.5, .linear)
                }
                var draws: [Double] = []
                for _ in 0..<resamples {
                    try Task.checkCancellation()
                    draws.append(statistic(values.indices.map { _ in values[random.index(below: values.count)] }))
                }
                draws.sort()
                estimate = statistic(values)
                // Few resamples can miss the estimate; the interval always holds it.
                lower = min(estimate, quantile(draws, (1 - level) / 2, .linear))
                upper = max(estimate, quantile(draws, (1 + level) / 2, .linear))
            case .proportionWilson:
                guard !values.isEmpty else { throw tooFew(group, "at least one value") }
                let z = -Normal.quantile((1 - level) / 2), share = sample.mean
                let center = (share + z * z / (2 * n)) / (1 + z * z / n)
                let margin = z / (1 + z * z / n) * (share * (1 - share) / n + z * z / (4 * n * n)).squareRoot()
                (estimate, lower, upper) = (share, share == 0 ? 0 : center - margin, share == 1 ? 1 : center + margin)
            }
            let line = try [integer(values.count), json(estimate), json(lower), json(upper)]
            lines.append(Line(group: index, values: line, rows: rows))
            fits.append([integer(values.count)])
        }
        let unit = interval.method == .proportionWilson ? nil : facts[interval.column]?.unit
        let method = switch interval.method {
        case .meanT: "Mean with \(percent) confidence interval (Student's t)"
        case .predictionT: "Mean with \(percent) prediction interval for one observation (Student's t)"
        case .meanBootstrap(let resamples, let seed): "Mean with \(percent) bootstrap percentile interval (\(resamples) resamples, seed \(seed))"
        case .medianBootstrap(let resamples, let seed): "Median with \(percent) bootstrap percentile interval (\(resamples) resamples, seed \(seed))"
        case .proportionWilson: "Proportion with \(percent) confidence interval (Wilson's score)"
        }
        return try finish([countColumn] + ["estimate", "lower", "upper"].map { column($0, unit: unit) }, fitted: [countColumn], method: method)
    }

    // MARK: Regression

    private mutating func estimate(_ regression: Definition.Regression) throws -> StatisticsResult {
        guard (regression.band == nil) == (regression.level == nil) else {
            throw PivotError(.contradiction, at: "level", "A band and its level belong together.")
        }
        guard (1...5).contains(regression.degree) else {
            throw PivotError(.contradiction, at: "degree", "The degree has to be between 1 and 5.")
        }
        let level = try regression.level.map { try self.level($0) }
        let fixed = try reservePlaces(regression.places)
        let terms = regression.degree + 1
        for (index, group) in groups.enumerated() {
            try Task.checkCancellation()
            let (values, rows) = try read([(regression.x, "x"), (regression.y, "y")], group)
            let (x, y) = (values[0], values[1])
            guard Set(x).count >= terms, level == nil || x.count > terms else {
                throw tooFew(group, (level == nil ? "" : "\(terms + 1) rows and ") + "\(terms) different values of x")
            }
            let curve = Polynomial(x: x, y: y, degree: regression.degree), height = Sample(values: y).mean
            let spread = y.reduce(0) { $0 + ($1 - height) * ($1 - height) }
            let rest = zip(x, y).reduce(0) { sum, point in
                let residual = point.1 - curve.value(at: point.0)
                return sum + residual * residual
            }
            let freedom = Double(x.count - terms)
            let error = freedom > 0 ? (rest / freedom).squareRoot() : nil
            // Without any spread in y there is nothing to explain.
            let explained = try Set(y).count > 1 ? Optional(json(max(0, 1 - rest / spread))) : .none
            try fits.append([integer(x.count)] + curve.powers.map { try json($0) } + [explained, error.map { try json($0) }])
            let critical = level.map { StudentT.critical(level: $0, degreesOfFreedom: freedom) }
            for place in fixed ?? places(regression.places, over: x) {
                let estimate = curve.value(at: place)
                var line = try [json(place), json(estimate)]
                if let critical, let error {
                    let own = regression.band == .prediction ? 1.0 : 0
                    let margin = critical * error * (own + curve.leverage(at: place)).squareRoot()
                    line += try [json(estimate - margin), json(estimate + margin)]
                }
                lines.append(Line(group: index, values: line, rows: rows))
            }
        }
        let (xUnit, yUnit) = (facts[regression.x]?.unit, facts[regression.y]?.unit)
        var columns = [column("x", .dimension, unit: xUnit, isRounded: fixed == nil), column("estimate", unit: yUnit)]
        var method = "Ordinary least squares " + (regression.degree == 1 ? "line" : "polynomial of degree \(regression.degree)")
        if let level, let band = regression.band {
            columns += [column("lower", unit: yUnit), column("upper", unit: yUnit)]
            let percent = "\(try JSON.number(level * 100, digits: 10).description) %"
            method += band == .mean ? " with \(percent) confidence band of the mean" : " with \(percent) prediction band for one observation"
        }
        let coefficients = [column("intercept", unit: yUnit), column("slope")]
            + (2..<max(2, terms)).map { column("coefficient-\($0)") }
        return try finish(columns, fitted: [countColumn] + coefficients + [column("r-squared"), column("residual-standard-error", unit: yUnit)],
                          method: method)
    }

    /// The places that are the same for every group, if any.
    private func reservePlaces(_ places: Definition.Regression.Places) throws -> [Double]? {
        switch places {
        case .points(let points):
            try reserve(count(points, atLeast: 2, at: "points"), groups.count)
            return nil
        case .at(let values):
            _ = try count(values.count, at: "at")
            try reserve(values.count, groups.count)
            return try values.enumerated().map { try constant($1, at: "at[\($0)]") }
        }
    }

    private func places(_ places: Definition.Regression.Places, over x: [Double]) -> [Double] {
        guard case .points(let points) = places, let from = x.min(), let to = x.max() else { return [] }
        return self.places(points, from: from, to: to)
    }

    private mutating func estimate(_ loess: Definition.Loess) throws -> StatisticsResult {
        let span = try constant(loess.span, at: "span")
        guard span > 0, span <= 1 else { throw PivotError(.contradiction, at: "span", "The span has to be above 0 and at most 1.") }
        _ = try count(loess.iterations, atLeast: 0, at: "iterations")
        let fixed = try reservePlaces(loess.places)
        for (index, group) in groups.enumerated() {
            let (values, rows) = try read([(loess.x, "x"), (loess.y, "y")], group)
            let neighbours = Int(span * Double(rows.count) + 1e-10)
            guard neighbours > 1, Set(values[0]).count > 1 else {
                throw tooFew(group, "two different values of x, and two rows in the span")
            }
            let curve = try LocalLines(x: values[0], y: values[1], neighbours: neighbours, iterations: loess.iterations)
            fits.append([integer(rows.count), integer(neighbours)])
            for (position, place) in (fixed ?? places(loess.places, over: values[0])).enumerated() {
                try Task.checkCancellation()
                guard place >= curve.x[0], place <= curve.x[curve.x.count - 1] else {
                    throw PivotError(.outsideDomain, at: "at[\(position)]", row: rows.first, "\(place) lies beyond the values of \(loess.x) in a group.")
                }
                try lines.append(Line(group: index, values: [json(place), json(curve.value(at: place))], rows: rows))
            }
        }
        return try finish(
            [column("x", .dimension, unit: facts[loess.x]?.unit, isRounded: fixed == nil), column("estimate", unit: facts[loess.y]?.unit)],
            fitted: [countColumn, column("neighbours", isRounded: false)],
            method: "Locally weighted lines (LOWESS), span \(JSON.number(loess.span).description), \(loess.iterations) robustness iterations")
    }

    // MARK: Histogram

    private mutating func estimate(_ histogram: Definition.Histogram) throws -> StatisticsResult {
        let unit = facts[histogram.column]?.unit
        let columns = [column("lower", .dimension, unit: unit), column("upper", .dimension, unit: unit), countColumn, column("share"),
                       column("density", unit: unit.map { "1/\($0)" })]
        let rule = switch histogram.bins {
        case .count: ""
        case .sturges: " by Sturges' rule"
        case .scott: " by Scott's rule"
        case .freedmanDiaconis: " by the Freedman–Diaconis rule"
        }
        guard !groups.isEmpty else { return try finish(columns, fitted: [countColumn], method: "Equally wide bins\(rule)") }
        let samples = try groups.map { try read([(histogram.column, "column")], $0) }
        let all = samples.flatMap { $0.values[0] }.sorted()
        guard let least = all.first, let most = all.last, least < most else {
            throw PivotError(.tooFewValues, at: "rows", "The bins need two different values.")
        }
        let n = Double(all.count), sample = Sample(values: all)
        let width: Double? = switch histogram.bins {
        case .count: nil
        case .sturges: (most - least) / (log2(n) + 1)
        // The standard deviation of all values, not that of a sample, as NumPy has it.
        case .scott: pow(24 * Double.pi.squareRoot() / n, 1.0 / 3) * sample.standardDeviation * ((n - 1) / n).squareRoot()
        case .freedmanDiaconis: 2 * (quantile(all, 0.75, .linear) - quantile(all, 0.25, .linear)) / pow(n, 1.0 / 3)
        }
        var bins = 0
        if let width {
            guard width > 0 else {
                throw PivotError(.tooFewValues, at: "bins", "Half of the values are the same, so the rule gives no width.")
            }
            let wanted = ((most - least) / width).rounded(.up)
            guard wanted <= Double(limits.resultRows) else {
                throw PivotError(.limitExceeded, at: "bins", "The rule asks for more than \(limits.resultRows) bins.")
            }
            bins = Int(wanted)
        } else if case .count(let count) = histogram.bins {
            bins = try self.count(count, at: "bins")
        }
        try reserve(bins, groups.count)
        // Rows are counted by the edges the result shows, not by hidden digits.
        let edges = try places(bins + 1, from: least, to: most).map { try json($0) }
        let limits = try edges.map { try constant($0.numberValue!, at: "column") }
        for (index, (values, rows)) in samples.enumerated() {
            try Task.checkCancellation()
            guard !rows.isEmpty else { throw tooFew(groups[index], "at least one value") }
            var members = [[Int]](repeating: [], count: bins)
            for (value, row) in zip(values[0], rows) {
                // The first edge that lies beyond the value.
                var (low, high) = (0, bins + 1)
                while low < high {
                    let middle = (low + high) / 2
                    let isBeyond = histogram.closure == .leftClosed ? limits[middle] > value : limits[middle] >= value
                    if isBeyond { high = middle } else { low = middle + 1 }
                }
                members[min(max(low - 1, 0), bins - 1)].append(row)
            }
            for (bin, rowsInside) in members.enumerated() {
                let share = Double(rowsInside.count) / Double(rows.count)
                try lines.append(Line(group: index, values: [
                    edges[bin], edges[bin + 1], integer(rowsInside.count), json(share), json(share * Double(bins) / (most - least)),
                ], rows: rowsInside))
            }
            fits.append([integer(rows.count)])
        }
        return try finish(columns, fitted: [countColumn], method: "\(bins) equally wide bins\(rule)")
    }

    // MARK: Classification

    private mutating func estimate(_ roc: Definition.ReceiverOperatingCharacteristic) throws -> StatisticsResult {
        for (index, group) in groups.enumerated() {
            try Task.checkCancellation()
            var scores: [(score: Double, isPositive: Bool, row: Int)] = []
            for row in group.rows {
                guard let label = source.rows[row][roc.label], !label.isNull, let score = try number(roc.score, row, at: "score") else {
                    omitted.insert(row)
                    continue
                }
                scores.append((score, label == roc.positive, row))
            }
            let positives = scores.count(where: \.isPositive), negatives = scores.count - positives
            guard positives > 0, negatives > 0 else { throw tooFew(group, "rows with the label \(roc.positive) and rows with another") }
            scores.sort { ($1.score, $0.row) < ($0.score, $1.row) }
            try reserve(Set(scores.map(\.score)).count + 1)
            lines.append(Line(group: index, values: [integer(0), nil, integer(0), integer(0), nil], rows: []))
            // Twice the area in units of one positive and one negative row, so that it stays a whole number.
            var (hits, alarms, area) = (0, 0, 0.0)
            var (start, order) = (0, 0)
            while start < scores.count {
                var end = start
                while end < scores.count, scores[end].score == scores[start].score { end += 1 }
                let found = scores[start..<end].count(where: \.isPositive)
                area += Double(end - start - found) * Double(2 * hits + found)
                hits += found
                alarms += end - start - found
                order += 1
                try lines.append(Line(group: index, values: [
                    integer(order), json(scores[start].score), json(Double(alarms) / Double(negatives)), json(Double(hits) / Double(positives)),
                    json(Double(hits) / Double(end)),
                ], rows: scores[start..<end].map(\.row)))
                start = end
            }
            try fits.append([integer(scores.count), integer(positives), integer(negatives), json(area / 2 / (Double(positives) * Double(negatives)))])
        }
        func count(_ name: String) -> PivotResult.Column {
            var column = countColumn
            column.name = name
            return column
        }
        return try finish([column("order", .dimension, isRounded: false), column("threshold", .dimension, unit: facts[roc.score]?.unit), column("false-positive-rate"), column("true-positive-rate"),
                           column("precision")],
                          fitted: [countColumn, count("positives"), count("negatives"), column("area-under-curve")],
                          method: "Receiver operating characteristic of \(roc.score) for \(roc.label) \(roc.positive.stringValue ?? roc.positive.description)")
    }

    // MARK: Quantiles

    private mutating func estimate(_ pairs: Definition.QuantilePairs) throws -> StatisticsResult {
        let probabilities: [Double]
        switch pairs.probabilities {
        case .points(let points):
            let points = try count(points, at: "points")
            try reserve(points, groups.count)
            probabilities = (0..<points).map { (Double($0) + 0.5) / Double(points) }
        case .values(let values):
            probabilities = try values.enumerated().map { try constant($1, at: "probabilities[\($0)]") }
            guard !probabilities.isEmpty, zip(probabilities, probabilities.dropFirst()).allSatisfy({ $0 < $1 }) else {
                throw PivotError(.contradiction, at: "probabilities", "Name probabilities that increase strictly.")
            }
            try reserve(values.count, groups.count)
        }
        let isNormal = pairs.reference == .normal
        guard let first = probabilities.first, let last = probabilities.last, isNormal ? first > 0 && last < 1 : first >= 0 && last <= 1 else {
            throw PivotError(.contradiction, at: "probabilities", "The probabilities have to lie between 0 and 1.")
        }
        var shared: [Double]?
        if case .group(let value) = pairs.reference {
            guard definition.within.count == 1 else {
                throw PivotError(.contradiction, at: "against.group", "It needs exactly one column in within.")
            }
            guard let position = groups.firstIndex(where: { $0.key == [value] }) else {
                throw PivotError(.outsideDomain, at: "against.group", "There is no group \(value).")
            }
            shared = try read([(pairs.column, "column")], groups[position]).values[0].sorted()
            guard shared?.isEmpty == false else { throw tooFew(groups[position], "at least one value") }
            groups.remove(at: position)
        }
        for (index, group) in groups.enumerated() {
            try Task.checkCancellation()
            let (values, rows) = try read([(pairs.column, "column")], group)
            let sorted = values[0].sorted()
            guard !sorted.isEmpty else { throw tooFew(group, "at least one value") }
            let sample = Sample(values: sorted)
            var fit: [JSON?] = [integer(sorted.count)]
            var reference = shared ?? []
            if isNormal {
                guard Set(sorted).count > 1 else { throw tooFew(group, "two different values") }
                fit += try [json(sample.mean), json(sample.standardDeviation)]
            }
            if case .column(let name) = pairs.reference {
                // The two columns are samples of their own, not pairs of values.
                reference = try read([(name, "against.column")], group).values[0].sorted()
                guard !reference.isEmpty else { throw tooFew(group, "a value in \(name)") }
            }
            fits.append(fit)
            for probability in probabilities {
                let x = isNormal ? sample.mean + sample.standardDeviation * Normal.quantile(probability)
                    : quantile(reference, probability, pairs.method)
                try lines.append(Line(group: index, values: [json(probability), json(x), json(quantile(sorted, probability, pairs.method))], rows: rows))
            }
        }
        let unit = facts[pairs.column]?.unit
        var referenceUnit = unit
        let against: String
        switch pairs.reference {
        case .normal: against = "the normal distribution with the mean and sample standard deviation"
        case .column(let name): (against, referenceUnit) = (name, facts[name]?.unit)
        case .group(let value): against = "\(definition.within[0]) \(value.stringValue ?? value.description)"
        }
        return try finish([column("probability", .dimension), column("x", unit: referenceUnit), column("y", unit: unit)],
                          fitted: [countColumn] + (isNormal ? [column("mean", unit: unit), column("standard-deviation", unit: unit)] : []),
                          method: "Quantiles (\(pairs.method.rawValue)) against \(against)")
    }

    // MARK: Correlation

    private mutating func estimate(_ correlation: Definition.Correlation) throws -> StatisticsResult {
        let columns = correlation.columns
        guard columns.count > 1, Set(columns).count == columns.count else {
            throw PivotError(.contradiction, at: "columns", "Name at least two different columns.")
        }
        try reserve(columns.count, columns.count, groups.count)
        for (index, group) in groups.enumerated() {
            var table = try columns.enumerated().map { place, name in
                try group.rows.map { row in
                    let value = try number(name, row, at: "columns[\(place)]")
                    if value == nil, correlation.missing == .refuse {
                        throw PivotError(.wrongType, at: "columns[\(place)]", row: row, "\(name) has no value.")
                    }
                    return value
                }
            }
            var rows = group.rows
            if correlation.missing == .completeRows {
                let kept = rows.indices.filter { place in table.allSatisfy { $0[place] != nil } }
                omitted.formUnion(Set(rows).subtracting(kept.map { rows[$0] }))
                table = table.map { column in kept.map { column[$0] } }
                rows = kept.map { rows[$0] }
            }
            fits.append([integer(rows.count)])
            var coefficients: [Int: (value: Double?, rows: [Int])] = [:]
            for a in columns.indices {
                for b in columns.indices.suffix(from: a) {
                    try Task.checkCancellation()
                    let both = rows.indices.filter { table[a][$0] != nil && table[b][$0] != nil }
                    var (x, y) = (both.map { table[a][$0]! }, both.map { table[b][$0]! })
                    if correlation.method == .spearman { (x, y) = (ranks(x), ranks(y)) }
                    let value = correlation.method == .kendall ? kendall(x, y) : pearson(x, y)
                    // A column correlates with itself exactly.
                    coefficients[a * columns.count + b] = (a == b && value != nil ? 1 : value, both.map { rows[$0] })
                }
            }
            for a in columns.indices {
                for b in columns.indices {
                    let (value, rows) = coefficients[min(a, b) * columns.count + max(a, b)]!
                    try lines.append(Line(group: index, values: [.string(columns[a]), .string(columns[b]), value.map { try json($0) }, integer(rows.count)],
                                          rows: rows))
                }
            }
        }
        var count = countColumn
        count.isAdditive = false
        let name = switch correlation.method {
        case .pearson: "Pearson"
        case .spearman: "Spearman"
        case .kendall: "Kendall (τ-b)"
        }
        return try finish([column("row", .dimension, isRounded: false), column("column", .dimension, isRounded: false), column("correlation"), count],
                          fitted: [countColumn], method: name + " correlation, "
                              + (correlation.missing == .completeRows ? "complete rows" : "complete pairs"))
    }

    // MARK: Sampling

    private mutating func estimate(_ sampling: Definition.Sampling) throws -> StatisticsResult {
        let frames = try count(sampling.frames, at: "frames")
        var random = SeededRandom(seed: sampling.seed)
        for (index, group) in groups.enumerated() {
            let (values, rows) = try read([(sampling.column, "column")], group)
            guard !rows.isEmpty else { throw tooFew(group, "at least one value") }
            let size = try count(sampling.size ?? rows.count, at: "size")
            try reserve(frames, size)
            fits.append([integer(rows.count)])
            let sample = Sample(values: values[0])
            if sampling.method == .normal, rows.count < 2 { throw tooFew(group, "at least two values") }
            if sampling.method == .subsample, size > rows.count { throw tooFew(group, "at least \(size) values to draw them without replacement") }
            let (mean, deviation) = sampling.method == .normal ? (sample.mean, sample.standardDeviation) : (0, 0)
            var order = rows
            for frame in 0..<frames {
                try Task.checkCancellation()
                order = rows
                for draw in 0..<size {
                    let value: JSON?, origin: [Int]
                    switch sampling.method {
                    case .normal:
                        value = try json(mean + deviation * Normal.quantile(random.fraction()))
                        origin = rows
                    case .bootstrap:
                        let row = rows[random.index(below: rows.count)]
                        (value, origin) = (source.rows[row][sampling.column], [row])
                    case .subsample:
                        // The first steps of a Fisher–Yates shuffle.
                        order.swapAt(draw, draw + random.index(below: rows.count - draw))
                        (value, origin) = (source.rows[order[draw]][sampling.column], [order[draw]])
                    }
                    lines.append(Line(group: index, values: [integer(frame), value], rows: origin))
                }
            }
        }
        let draws = switch sampling.method {
        case .bootstrap: "drawn with replacement"
        case .subsample: "drawn without replacement"
        case .normal: "drawn from the normal distribution with the mean and sample standard deviation"
        }
        return try finish([column("frame", .dimension, isRounded: false),
                           column("value", unit: facts[sampling.column]?.unit, isRounded: sampling.method == .normal)],
                          fitted: [countColumn], method: "\(frames) frames \(draws), seed \(sampling.seed)")
    }
}
