// SPDX-License-Identifier: Apache-2.0
import JSON
import Pivot
@testable import PivotStatistics
import Testing

/// What SciPy and NumPy say about the same rows.
let reference: JSON = try! JSON.parse(referenceText)

func evaluate(_ definition: String, _ rows: JSON? = nil) throws -> StatisticsResult {
    try StatisticsDefinition(json: JSON.parse(definition)).evaluate(PivotSource(json: rows ?? reference["rows"]!))
}

func evaluate(_ definition: String, _ rows: String) throws -> StatisticsResult { try evaluate(definition, JSON.parse(rows)) }

extension JSON {
    subscript(name: String) -> JSON? { objectValue?[name] }
    var double: Double { try! numberValue!.doubleValue(policy: .rounded) }
    var doubles: [Double] { arrayValue!.map(\.double) }
}

extension PivotResult {
    func doubles(_ column: String) -> [Double] { rows.indices.map { self[$0, column]!.double } }
}

/// Equal to 11 digits, one less than results have.
func expectClose(_ values: [Double], _ expected: [Double], sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(values.count == expected.count, sourceLocation: sourceLocation)
    for (value, other) in zip(values, expected) {
        #expect(abs(value - other) <= 1e-11 * max(abs(value), abs(other), 1e-3), "\(value) is not \(other)", sourceLocation: sourceLocation)
    }
}

func expectFailure(_ code: PivotError.Code, at path: String? = nil, _ definition: String, _ rows: String? = nil,
                   sourceLocation: SourceLocation = #_sourceLocation) {
    do {
        _ = try evaluate(definition, rows.map { try JSON.parse($0) })
        Issue.record("expected \(code)", sourceLocation: sourceLocation)
    } catch let error as PivotError {
        #expect(error.code == code, "\(error)", sourceLocation: sourceLocation)
        if let path { #expect(error.path == path, sourceLocation: sourceLocation) }
    } catch {
        Issue.record(error, sourceLocation: sourceLocation)
    }
}

@Suite("Against SciPy")
struct ReferenceTests {
    @Test func distributions() {
        for pair in reference["normal"]!.arrayValue!.map(\.doubles) {
            let value = Normal.quantile(pair[0])
            #expect(abs(value - pair[1]) <= 1e-13 * max(1, abs(pair[1])), "p = \(pair[0]): \(value) is not \(pair[1])")
        }
        for triple in reference["student"]!.arrayValue!.map(\.doubles) {
            let value = StudentT.critical(level: triple[0], degreesOfFreedom: triple[1])
            #expect(abs(value - triple[2]) <= 1e-11 * triple[2], "\(triple): \(value)")
        }
    }

    @Test(arguments: ["silverman", "scott"]) func densityByRule(rule: String) throws {
        let expected = reference[rule]!
        let result = try evaluate(#"{"version": 1, "op": "density", "column": "y", "bandwidth": "\#(rule)", "points": 9}"#)
        expectClose(result.table.doubles("x"), expected["x"]!.doubles)
        expectClose(result.table.doubles("density"), expected["density"]!.doubles)
        expectClose(result.groups.doubles("bandwidth"), [expected["bandwidth"]!.double])
    }

    @Test func weightedDensityAndNormalReference() throws {
        let weighted = try evaluate(#"{"version": 1, "op": "density", "column": "y", "weight": "w", "bandwidth": 1.5, "from": 0, "to": 20, "points": 5}"#)
        expectClose(weighted.table.doubles("density"), reference["weighted"]!["density"]!.doubles)
        let normal = try evaluate(#"{"version": 1, "op": "density", "column": "y", "bandwidth": 1.5, "from": 0, "to": 20, "points": 5, "reference": "normal"}"#)
        expectClose(normal.table.doubles("reference"), reference["weighted"]!["reference"]!.doubles)
    }

    @Test func jointDensity() throws {
        let result = try evaluate(#"{"version": 1, "op": "density", "x": "x", "y": "y", "bandwidth": "scott", "points": 4}"#)
        let expected = reference["joint"]!.arrayValue!.map(\.doubles)
        for (index, name) in ["x", "y", "density"].enumerated() { expectClose(result.table.doubles(name), expected.map { $0[index] }) }
    }

    @Test func intervals() throws {
        for (method, level) in [("mean-t", 0.95), ("prediction-t", 0.8)] {
            let result = try evaluate(#"{"version": 1, "op": "interval", "column": "y", "method": "\#(method)", "level": \#(level)}"#).table
            expectClose(result.doubles("lower") + result.doubles("upper"), reference[method]!.doubles)
        }
        for ((successes, total), expected) in zip([(7, 20), (0, 12), (12, 12)], reference["wilson"]!.arrayValue!) {
            let rows = JSON.array((0..<total).map { JSON.object(["v": .boolean($0 < successes)]) })
            let result = try evaluate(#"{"version": 1, "op": "interval", "column": "v", "method": "proportion-wilson", "level": 0.95}"#, rows).table
            expectClose(result.doubles("lower") + result.doubles("upper"), expected.doubles)
            #expect(result[0, "count"]?.intValue == total)
        }
    }

    @Test(arguments: ["mean", "prediction"]) func regression(band: String) throws {
        let expected = reference["regression"]!
        let result = try evaluate(#"{"version": 1, "op": "regression", "x": "x", "y": "y", "at": [0, 10, 30], "band": "\#(band)", "level": 0.9}"#)
        for name in ["slope", "intercept", "r-squared", "residual-standard-error"] {
            expectClose(result.groups.doubles(name), [expected[name]!.double])
        }
        let places = expected[band]!.arrayValue!.map(\.doubles)
        expectClose(result.table.doubles("estimate"), places.map { $0[1] })
        expectClose(result.table.doubles("lower"), places.map { $0[1] - $0[2] })
        expectClose(result.table.doubles("upper"), places.map { $0[1] + $0[2] })
    }

    @Test func correlations() throws {
        let pearson = try evaluate(#"{"version": 1, "op": "correlation", "columns": ["x", "y"], "method": "pearson", "missing": "refuse"}"#).table
        expectClose(pearson.doubles("correlation"), [1, reference["pearson"]!.double, reference["pearson"]!.double, 1])
        // Rounded, so that there are ties.
        let rounded = JSON.array(try reference["rows"]!.arrayValue!.map { row in
            JSON.object(["x": .number(try .fromFiniteDouble(row["x"]!.double.rounded(.toNearestOrEven))),
                         "y": .number(try .fromFiniteDouble(row["y"]!.double.rounded(.toNearestOrEven)))])
        })
        let spearman = try evaluate(#"{"version": 1, "op": "correlation", "columns": ["x", "y"], "method": "spearman", "missing": "refuse"}"#, rounded).table
        expectClose([spearman.doubles("correlation")[1]], [reference["spearman"]!.double])
        let kendall = try evaluate(#"{"version": 1, "op": "correlation", "columns": ["x", "y"], "method": "kendall", "missing": "refuse"}"#, rounded).table
        expectClose([kendall.doubles("correlation")[1]], [reference["kendall"]!.double])
    }

    @Test func polynomials() throws {
        // Years, where powers of x would lose their digits.
        let years = JSON.array(try reference["rows"]!.arrayValue!.map { row in
            JSON.object(["x": .number(try .fromFiniteDouble(2000 + row["x"]!.double)), "y": row["y"]!])
        })
        for expected in reference["polynomials"]!.arrayValue! {
            let degree = expected["degree"]!
            for (band, name) in [("mean", "mean_ci"), ("prediction", "obs_ci")] {
                let result = try evaluate(#"{"version": 1, "op": "regression", "x": "x", "y": "y", "degree": \#(degree), "at": [2001, 2010, 2021], "band": "\#(band)", "level": 0.9}"#, years)
                expectClose(result.table.doubles("estimate"), expected["mean"]!.doubles)
                expectClose(result.table.doubles("lower"), expected[name + "_lower"]!.doubles)
                expectClose(result.table.doubles("upper"), expected[name + "_upper"]!.doubles)
                for name in ["r-squared", "residual-standard-error"] { expectClose(result.groups.doubles(name), [expected[name]!.double]) }
            }
        }
        let cubic = try evaluate(#"{"version": 1, "op": "regression", "x": "x", "y": "y", "degree": 3}"#).groups
        expectClose(["intercept", "slope", "coefficient-2", "coefficient-3"].flatMap(cubic.doubles), reference["powers"]!.doubles)
    }

    @Test func loess() throws {
        for expected in reference["loess"]!.arrayValue! {
            let result = try evaluate(#"{"version": 1, "op": "loess", "x": "x", "y": "y", "span": \#(expected["span"]!), "iterations": \#(expected["iterations"]!), "points": 7}"#)
            expectClose(result.table.doubles("estimate"), expected["estimate"]!.doubles)
        }
    }

    @Test(arguments: ["sturges", "scott", "freedman-diaconis", "7"]) func histogram(bins: String) throws {
        let expected = reference["histogram"]![bins]!, isCount = Int(bins) != nil
        let result = try evaluate(#"{"version": 1, "op": "histogram", "column": "y", "bins": \#(isCount ? bins : "\"\(bins)\"")}"#).table
        expectClose(result.doubles("lower") + [result.doubles("upper").last!], expected["edges"]!.doubles)
        #expect(result.doubles("count") == expected["count"]!.doubles)
        expectClose(result.doubles("density"), expected["density"]!.doubles)
        #expect(result.rows.map(\.sourceRows.count) == expected["count"]!.doubles.map { Int($0) })
    }

    @Test func roc() throws {
        let expected = reference["roc"]!
        let result = try evaluate(#"{"version": 1, "op": "roc", "score": "s", "label": "l", "positive": true}"#, expected["rows"]!)
        expectClose(result.table.doubles("false-positive-rate"), expected["false"]!.doubles)
        expectClose(result.table.doubles("true-positive-rate"), expected["true"]!.doubles)
        #expect(result.table[0, "threshold"] == nil && result.table[0, "precision"] == nil)
        #expect(result.table.rows.dropFirst().map { $0.values[0]!.double } == expected["thresholds"]!.doubles)
        expectClose(result.groups.doubles("area-under-curve"), [expected["auc"]!.double])
        #expect(Set(result.table.rows.flatMap(\.sourceRows)) == Set(0..<40))
    }

    @Test(arguments: PivotDefinition.QuantileMethod.allCases) func quantiles(method: PivotDefinition.QuantileMethod) throws {
        let expected = reference["quantile"]![method.rawValue]!.doubles
        let levels = "[0.01, 0.25, 0.5, 0.9, 0.999]"
        let result = try evaluate(#"{"version": 1, "op": "quantile", "column": "y", "against": "normal", "probabilities": \#(levels), "method": "\#(method.rawValue)"}"#).table
        expectClose(result.doubles("y"), expected)
        // The exact module agrees.
        let exact = try PivotDefinition(measures: [0.01, 0.25, 0.5, 0.9, 0.999].enumerated().map { index, p in
            try .init("q\(index)", .quantile(probability: .fromFiniteDouble(p), method), of: "y")
        }).evaluate(PivotSource(json: reference["rows"]!))
        expectClose(exact.rows[0].values.map { $0!.double }, expected)
    }
}

@Suite("Groups, provenance and errors")
struct EstimationTests {
    let rows = #"[{"g": "a", "v": 1}, {"g": "b", "v": 10}, {"g": "a", "v": 3}, {"g": "b", "v": 14}, {"g": "a"}, {"g": "a", "v": 5}, {"g": "b", "v": 12}]"#

    @Test func groupsShareTheirPlaces() throws {
        let result = try evaluate(#"{"version": 1, "op": "density", "column": "v", "bandwidth": 1, "points": 200, "within": ["g"], "reference": "normal"}"#, rows)
        let x = result.table.doubles("x")
        #expect(Array(x[..<200]) == Array(x[200...]))
        #expect(x[0] == -2 && x[199] == 17)
        #expect(result.table.rows[0].sourceRows == [0, 2, 5])
        #expect(result.table.rows[399].sourceRows == [1, 3, 6])
        #expect(result.rowsWithoutValue == 1)
        #expect(result.groups.doubles("count") == [3, 3])
        #expect(result.groups.doubles("mean") == [3, 12])
        // The area under each curve is 1, up to the tails.
        let step = x[1] - x[0]
        for start in [0, 200] {
            #expect(abs(result.table.doubles("density")[start..<(start + 200)].reduce(0, +) * step - 1) < 0.002)
        }
        #expect(result.method == "Gaussian kernel density, bandwidth 1; reference: normal distribution with the mean and sample standard deviation")
    }

    @Test func unitsAndNames() throws {
        let definition = try StatisticsDefinition(json: JSON.parse(#"{"version": 1, "op": "density", "column": "v", "bandwidth": 1, "points": 2, "within": ["g"], "output": [{"column": "g", "as": "series"}, "density", {"column": "x", "as": "value"}]}"#))
        let result = try definition.evaluate(PivotSource(columns: [.init("v", unit: "ms", isAdditive: true)], json: JSON.parse(rows))).table
        #expect(result.columns.map(\.name) == ["series", "density", "value"])
        #expect(result.columns.map(\.unit) == [nil, "1/ms", "ms"])
        #expect(result.columns.allSatisfy { $0.isAdditive == false })
    }

    @Test func bootstrapDependsOnlyOnTheSeed() throws {
        func interval(_ seed: Int, _ method: String = "mean-bootstrap") throws -> [Double] {
            let result = try evaluate(#"{"version": 1, "op": "interval", "column": "y", "method": "\#(method)", "resamples": 2000, "seed": \#(seed), "level": 0.95}"#).table
            return result.doubles("lower") + result.doubles("estimate") + result.doubles("upper")
        }
        let first = try interval(1)
        #expect(try interval(1) == first)
        #expect(try interval(2) != first)
        // Close to the interval by formula, which holds here.
        let formula = reference["mean-t"]!.doubles
        #expect(abs(first[0] - formula[0]) < 0.3 && abs(first[2] - formula[1]) < 0.3)
        let median = try interval(1, "median-bootstrap")
        #expect(median[0] < median[1] && median[1] < median[2])
    }

    @Test func samplesComeFromTheirRows() throws {
        for method in ["bootstrap", "subsample"] {
            let result = try evaluate(#"{"version": 1, "op": "sampling", "column": "v", "method": "\#(method)", "frames": 4, "size": 3, "seed": 7, "within": ["g"]}"#, rows).table
            #expect(result.rows.count == 24)
            let source = try JSON.parse(rows).arrayValue!
            for (index, row) in result.rows.enumerated() {
                #expect(row.sourceRows.count == 1)
                #expect(result[index, "value"] == source[row.sourceRows[0]]["v"])
                #expect(result[index, "g"] == source[row.sourceRows[0]]["g"])
                #expect(result[index, "frame"]?.intValue == index / 3 % 4)
            }
            guard method == "subsample" else { continue }
            #expect(Set(result.rows[0..<3].flatMap(\.sourceRows)) == [0, 2, 5])
        }
        // These numbers are part of what a seed means and must not change.
        let normal = try evaluate(#"{"version": 1, "op": "sampling", "column": "v", "method": "normal", "frames": 1, "size": 3, "seed": 7}"#, #"[{"v": -1}, {"v": 0}, {"v": 1}]"#).table
        let draws = try evaluate(#"{"version": 1, "op": "sampling", "column": "v", "method": "bootstrap", "frames": 1, "size": 8, "seed": 7}"#, #"[{"v": 0}, {"v": 1}, {"v": 2}]"#).table
        #expect(normal.doubles("value") == [-0.279762796054, -2.12512014482, 1.28589806593])
        #expect(draws.doubles("value") == [1, 0, 2, 1, 1, 0, 1, 0])
    }

    @Test func manyNormalDrawsAreNormal() throws {
        let result = try evaluate(#"{"version": 1, "op": "sampling", "column": "y", "method": "normal", "frames": 1, "size": 20000, "seed": 3}"#)
        let drawn = Sample(values: result.table.doubles("value")), given = Sample(values: reference["rows"]!.arrayValue!.map { $0["y"]!.double })
        #expect(abs(drawn.mean - given.mean) < 0.03 * given.standardDeviation)
        #expect(abs(drawn.standardDeviation / given.standardDeviation - 1) < 0.02)
    }

    @Test func quantilesOfTwoSamples() throws {
        let groups = try evaluate(#"{"version": 1, "op": "quantile", "column": "v", "against": {"group": "a"}, "points": 3, "method": "linear-r7", "within": ["g"]}"#, rows).table
        #expect(groups.rows.count == 3)
        #expect(groups[0, "g"] == "b")
        #expect(groups.doubles("probability") == [0.166666666667, 0.5, 0.833333333333])
        expectClose(groups.doubles("x"), [5.0 / 3, 3, 13.0 / 3])
        expectClose(groups.doubles("y"), [32.0 / 3, 12, 40.0 / 3])
        let columns = try evaluate(#"{"version": 1, "op": "quantile", "column": "a", "against": {"column": "b"}, "probabilities": [0, 1], "method": "linear-r7"}"#,
                                   #"[{"a": 1, "b": 5}, {"a": 2}, {"b": 7}]"#).table
        #expect(columns.doubles("x") == [5, 7])
        #expect(columns.doubles("y") == [1, 2])
    }

    @Test func missingValuesInACorrelation() throws {
        let rows = #"[{"a": 1, "b": 2, "c": 5}, {"a": 2, "b": 4, "c": 5}, {"a": 3, "c": 5}, {"a": 4, "b": 1, "c": 5}]"#
        func matrix(_ missing: String) throws -> PivotResult {
            try evaluate(#"{"version": 1, "op": "correlation", "columns": ["a", "b", "c"], "method": "pearson", "missing": "\#(missing)"}"#, rows).table
        }
        let pairs = try matrix("complete-pairs")
        #expect(pairs.doubles("count") == [4, 3, 4, 3, 3, 3, 4, 3, 4])
        #expect(pairs[0, "correlation"] == 1)
        #expect(pairs[1, "correlation"] == pairs[3, "correlation"])
        #expect(pairs[8, "correlation"] == nil) // c never varies
        #expect(pairs.rows[1].sourceRows == [0, 1, 3])
        #expect(try matrix("complete-rows").doubles("count") == Array(repeating: 3, count: 9))
        #expect(throws: PivotError.self) { try matrix("refuse") }
    }

    @Test func aLineWithoutABand() throws {
        let result = try evaluate(#"{"version": 1, "op": "regression", "x": "x", "y": "y", "points": 2, "within": ["g"]}"#,
                                  #"[{"g": 1, "x": 0, "y": 1}, {"g": 1, "x": 2, "y": 5}, {"g": 2, "x": 1, "y": 4}, {"g": 2, "x": 3, "y": 4}, {"g": 2, "x": 5, "y": 4}]"#)
        #expect(result.table.doubles("x") == [0, 2, 1, 5])
        #expect(result.table.doubles("estimate") == [1, 5, 4, 4])
        #expect(result.table.columns.map(\.name) == ["g", "x", "estimate"])
        #expect(result.groups[1, "r-squared"] == nil) // y never varies
        #expect(result.groups[0, "residual-standard-error"] == nil)
    }

    @Test func binsAreClosedAsDeclared() throws {
        let rows = #"[{"g": 1, "v": 0}, {"g": 1, "v": 1}, {"g": 2, "v": 1}, {"g": 2, "v": 2}, {"g": 2}]"#
        func counts(_ closure: String) throws -> [Double] {
            try evaluate(#"{"version": 1, "op": "histogram", "column": "v", "bins": 2, "closure": "\#(closure)", "within": ["g"]}"#, rows).table.doubles("count")
        }
        #expect(try counts("left-closed-right-open-last-closed") == [1, 1, 0, 2])
        #expect(try counts("left-open-right-closed-first-closed") == [2, 0, 1, 1])
    }

    @Test func loessSurvivesRowsAtOnePlace() throws {
        let rows = #"[{"x": 1, "y": 2}, {"x": 1, "y": 4}, {"x": 1, "y": 3}, {"x": 5, "y": 9}, {"x": 5, "y": 9}, {"x": 5, "y": 9}]"#
        let result = try evaluate(#"{"version": 1, "op": "loess", "x": "x", "y": "y", "span": 0.5, "at": [1, 5]}"#, rows).table
        #expect(result.doubles("estimate") == [3, 9])
        expectFailure(.outsideDomain, at: "at[0]", #"{"version": 1, "op": "loess", "x": "x", "y": "y", "span": 0.5, "at": [6]}"#, rows)
    }

    @Test func kendallCountsLikeAllPairs() {
        var random = SeededRandom(seed: 5)
        for count in 2..<40 {
            let x = (0..<count).map { _ in Double(random.index(below: 7)) }, y = (0..<count).map { _ in Double(random.index(below: 5)) }
            var (sum, tiedX, tiedY) = (0.0, 0.0, 0.0)
            for a in 0..<count {
                for b in 0..<a {
                    sum += (x[a] - x[b]).sign(y[a] - y[b])
                    tiedX += x[a] == x[b] ? 0 : 1
                    tiedY += y[a] == y[b] ? 0 : 1
                }
            }
            let expected = tiedX * tiedY == 0 ? nil : sum / (tiedX * tiedY).squareRoot()
            let value = kendall(x, y)
            #expect((value == nil) == (expected == nil))
            if let value, let expected { #expect(abs(value - expected) < 1e-12) }
        }
    }

    @Test func mistakesAreNamed() {
        expectFailure(.contradiction, at: "degree", #"{"version": 1, "op": "regression", "x": "x", "y": "y", "degree": 6}"#)
        expectFailure(.tooFewValues, #"{"version": 1, "op": "regression", "x": "v", "y": "v", "degree": 2}"#, #"[{"v": 1}, {"v": 2}, {"v": 2}]"#)
        expectFailure(.contradiction, at: "span", #"{"version": 1, "op": "loess", "x": "x", "y": "y", "span": 1.1}"#)
        expectFailure(.tooFewValues, #"{"version": 1, "op": "loess", "x": "x", "y": "y", "span": 0.04}"#)
        expectFailure(.tooFewValues, at: "bins", #"{"version": 1, "op": "histogram", "column": "v", "bins": "freedman-diaconis"}"#, #"[{"v": 1}, {"v": 1}, {"v": 1}, {"v": 1}, {"v": 9}]"#)
        expectFailure(.tooFewValues, #"{"version": 1, "op": "roc", "score": "x", "label": "w", "positive": 100}"#)
        expectFailure(.unknownColumn, at: "column", #"{"version": 1, "op": "density", "column": "z", "bandwidth": 1}"#)
        expectFailure(.tooFewValues, at: "within", #"{"version": 1, "op": "interval", "column": "v", "method": "mean-t", "level": 0.95, "within": ["g"]}"#, #"[{"g": 1, "v": 1}, {"g": 1, "v": 2}, {"g": 2, "v": 1}]"#)
        expectFailure(.tooFewValues, at: "rows", #"{"version": 1, "op": "density", "column": "v", "bandwidth": "silverman"}"#, #"[{"v": 1}, {"v": 1}]"#)
        expectFailure(.tooFewValues, #"{"version": 1, "op": "regression", "x": "v", "y": "v"}"#, #"[{"v": 1}, {"v": 1}]"#)
        expectFailure(.tooFewValues, #"{"version": 1, "op": "sampling", "column": "v", "method": "subsample", "frames": 1, "size": 3, "seed": 1}"#, #"[{"v": 1}, {"v": 1}]"#)
        expectFailure(.wrongType, at: "column", #"{"version": 1, "op": "density", "column": "v", "bandwidth": 1}"#, #"[{"v": "1"}]"#)
        expectFailure(.wrongType, at: "column", #"{"version": 1, "op": "interval", "column": "v", "method": "proportion-wilson", "level": 0.9}"#, #"[{"v": 2}]"#)
        expectFailure(.contradiction, at: "level", #"{"version": 1, "op": "interval", "column": "y", "method": "mean-t", "level": 95}"#)
        expectFailure(.contradiction, at: "bandwidth", #"{"version": 1, "op": "density", "column": "y", "weight": "w", "bandwidth": "scott"}"#)
        expectFailure(.contradiction, at: "bandwidth", #"{"version": 1, "op": "density", "column": "y", "bandwidth": 0}"#)
        expectFailure(.limitExceeded, #"{"version": 1, "op": "density", "column": "y", "bandwidth": 1, "points": 2000000}"#)
        expectFailure(.limitExceeded, #"{"version": 1, "op": "sampling", "column": "y", "method": "bootstrap", "frames": 9000000000000000000, "seed": 1}"#)
        expectFailure(.duplicateColumn, #"{"version": 1, "op": "density", "column": "y", "bandwidth": 1, "within": ["x"]}"#)
        expectFailure(.malformedDefinition, at: "bandwidth", #"{"version": 1, "op": "density", "column": "y"}"#)
        expectFailure(.malformedDefinition, at: "seed", #"{"version": 1, "op": "sampling", "column": "y", "method": "bootstrap", "frames": 1}"#)
        expectFailure(.malformedDefinition, at: "level", #"{"version": 1, "op": "regression", "x": "x", "y": "y", "band": "mean"}"#)
        expectFailure(.malformedDefinition, at: "level", #"{"version": 1, "op": "regression", "x": "x", "y": "y", "level": 0.9}"#)
        expectFailure(.malformedDefinition, at: "op", #"{"version": 1, "op": "median", "column": "y"}"#)
    }

    @Test func noRowsGiveNoGroups() throws {
        let result = try evaluate(#"{"version": 1, "op": "density", "column": "v", "bandwidth": 1, "within": ["g"]}"#, "[]")
        #expect(result.table.rows.isEmpty && result.groups.rows.isEmpty)
        expectFailure(.tooFewValues, #"{"version": 1, "op": "density", "column": "v", "bandwidth": 1}"#, "[]")
    }

    @Test(arguments: [
        #"{"version": 1, "op": "density", "column": "v", "weight": "w", "bandwidth": 0.5, "points": 10, "from": 0, "to": 1, "reference": "normal", "within": ["g"], "output": ["x", {"column": "density", "as": "d"}], "digits": 6}"#,
        #"{"version": 1, "op": "density", "x": "a", "y": "b", "weight": "w", "bandwidth": {"x": 1, "y": 2}, "points": 10}"#,
        #"{"version": 1, "op": "density", "x": "a", "y": "b", "bandwidth": "scott", "points": 10}"#,
        #"{"version": 1, "op": "interval", "column": "v", "method": "mean-t", "level": 0.95}"#,
        #"{"version": 1, "op": "interval", "column": "v", "method": "median-bootstrap", "resamples": 100, "seed": 18446744073709551615, "level": 0.95}"#,
        #"{"version": 1, "op": "regression", "x": "a", "y": "b", "at": [1, 2.5], "band": "prediction", "level": 0.8}"#,
        #"{"version": 1, "op": "regression", "x": "a", "y": "b", "points": 2}"#,
        #"{"version": 1, "op": "quantile", "column": "v", "against": "normal", "points": 20, "method": "linear-r7"}"#,
        #"{"version": 1, "op": "quantile", "column": "v", "against": {"group": 3}, "probabilities": [0.1, 0.9], "method": "weibull-r6", "within": ["g"]}"#,
        #"{"version": 1, "op": "quantile", "column": "v", "against": {"column": "w"}, "points": 2, "method": "inverse-cdf-r1"}"#,
        #"{"version": 1, "op": "correlation", "columns": ["a", "b"], "method": "spearman", "missing": "complete-pairs"}"#,
        #"{"version": 1, "op": "sampling", "column": "v", "method": "bootstrap", "frames": 20, "size": 5, "seed": 1}"#,
        #"{"version": 1, "op": "regression", "x": "a", "y": "b", "degree": 3, "points": 2}"#,
        #"{"version": 1, "op": "loess", "x": "a", "y": "b", "span": 0.5, "iterations": 0, "at": [1]}"#,
        #"{"version": 1, "op": "histogram", "column": "v", "bins": "scott", "closure": "left-open-right-closed-first-closed"}"#,
        #"{"version": 1, "op": "histogram", "column": "v", "bins": 12, "closure": "left-closed-right-open-last-closed", "within": ["g"]}"#,
        #"{"version": 1, "op": "roc", "score": "s", "label": "l", "positive": "spam"}"#,
    ]) func jsonRoundTrip(text: String) throws {
        let json = try JSON.parse(text)
        let definition = try StatisticsDefinition(json: json)
        #expect(definition.json == json)
        #expect(try StatisticsDefinition(json: definition.json) == definition)
    }

    @Test func cancellationStopsAnEstimate() async throws {
        let source = try PivotSource(json: reference["rows"]!)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try StatisticsDefinition(.density(.init(of: "y", bandwidth: .scott))).evaluate(source)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

extension Double {
    /// Whether this and another difference point the same way: 1, −1, or 0 if either is 0.
    fileprivate func sign(_ other: Double) -> Double { self * other == 0 ? 0 : self * other > 0 ? 1 : -1 }
}
