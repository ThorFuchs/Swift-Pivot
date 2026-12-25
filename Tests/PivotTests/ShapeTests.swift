// SPDX-License-Identifier: Apache-2.0
import JSON
import Testing
@testable import Pivot

@Suite("Columns into rows and back")
struct ReshapingTests {
    let cars = #"[{"car": "A", "speed": 180, "range": 400, "noise": 60}, {"car": "B", "speed": 240, "range": 300, "noise": null}]"#

    @Test func unpivotRepeatsTheOtherColumns() throws {
        let result = try evaluate("""
        {"version": 1, "unpivot": {"columns": ["speed", {"column": "noise", "as": 2}], "name": "axis", "value": "value"},
         "select": ["car", "axis", "value", "range"]}
        """, cars)
        #expect(lines(result) == ["A|speed|180|400", "A|2|60|400", "B|speed|240|300", "B|2|null|300"])
        #expect(result.rows.map(\.sourceRows) == [[0], [0], [1], [1]])
    }

    @Test func unpivotedRowsAreFilteredAndMeasured() throws {
        let result = try evaluate("""
        {"version": 1, "unpivot": {"columns": ["speed", "range"], "name": "axis", "value": "value"},
         "filter": [{"column": "value", "op": "greater", "value": 200}],
         "groupBy": ["car"], "measures": [{"as": "n", "op": "count"}, {"as": "high", "op": "max", "column": "value"}]}
        """, cars)
        #expect(lines(result) == ["A|1|400", "B|2|300"])
        #expect(result.rows.map(\.sourceRows) == [[0], [1]])
        #expect(result.filteredRows == 1)
    }

    @Test func unpivotKeepsWhatItsColumnsShare() throws {
        func value(_ columns: [PivotSource.Column]) throws -> PivotResult.Column {
            let source = PivotSource(columns: columns, rows: [["a": 1, "b": 2]])
            return try PivotDefinition(unpivot: .init([.init("a"), .init("b")], name: "n", value: "v"), select: ["v"])
                .evaluate(source).columns[0]
        }
        let same = try value([.init("a", unit: "EUR", isAdditive: true), .init("b", unit: "EUR", isAdditive: true)])
        #expect(same.unit == "EUR" && same.isAdditive == true)
        let mixed = try value([.init("a", unit: "km", isAdditive: true), .init("b", unit: "h", isAdditive: true)])
        #expect(mixed.unit == nil && mixed.isAdditive == false)
        #expect(throws: PivotError.self) {
            try PivotDefinition(unpivot: .init([.init("a"), .init("b")], name: "n", value: "v"), measures: [.init("t", .sum, of: "v")])
                .evaluate(PivotSource(columns: [.init("a", unit: "km"), .init("b", unit: "h")], rows: [["a": 1, "b": 2]]))
        }
    }

    @Test func unpivotNamesItsMistakes() {
        expectFailure(.unknownColumn, at: "unpivot.columns[1]", #"{"version": 1, "unpivot": {"columns": ["speed", "sped"], "name": "n", "value": "v"}, "select": ["v"]}"#, cars)
        expectFailure(.duplicateColumn, at: "unpivot.name", #"{"version": 1, "unpivot": {"columns": ["speed"], "name": "car", "value": "v"}, "select": ["v"]}"#, cars)
        expectFailure(.unknownColumn, at: "select[0]", #"{"version": 1, "unpivot": {"columns": ["speed"], "name": "n", "value": "v"}, "select": ["speed"]}"#, cars)
        // The row in the message is the source's.
        do {
            _ = try evaluate(#"{"version": 1, "unpivot": {"columns": ["range", "speed"], "name": "n", "value": "v"}, "measures": [{"as": "m", "op": "median", "column": "v"}]}"#,
                             #"[{"speed": 1, "range": 1}, {"speed": "x", "range": 1}]"#)
            Issue.record("expected an error")
        } catch { #expect((error as? PivotError)?.row == 1) }
    }

    let months = """
    {"version": 1, "groupBy": ["region", "month"], "measures": [{"as": "total", "op": "sum", "column": "amount"}],
     "pivot": {"rows": ["region"], "column": "month", "value": "total", "values": [{"value": "2026-01", "as": "before"}, {"value": "2026-02", "as": "after"}]}
    """

    @Test func pivotPairsTwoPeriods() throws {
        let result = try evaluate(months + #", "calculate": [{"as": "factor", "op": "ratio", "column": "after", "to": {"column": "before"}}], "digits": 4}"#)
        #expect(lines(result) == ["North|31.9|35.1|1.1", "South|48.5|0.3|0.006186"])
        #expect(result.columns.map(\.name) == ["region", "before", "after", "factor"])
        #expect(result.columns.map(\.unit) == [nil, "EUR", "EUR", nil])
        #expect(result.rows.map(\.sourceRows) == [[0, 1, 2], [3, 4, 5]])
    }

    @Test func pivotWithoutHeadingsUsesTheValuesThatOccur() throws {
        let rows = #"[{"k": "a", "t": 2, "v": 1}, {"k": "b", "t": "x", "v": 2}, {"k": "a", "t": "x"}]"#
        let result = try evaluate(#"{"version": 1, "select": ["k", "t", "v"], "pivot": {"rows": ["k"], "column": "t", "value": "v"}}"#, rows)
        #expect(result.columns.map(\.name) == ["k", "2", "x"])
        #expect(lines(result) == ["a|1|-", "b|-|2"])
    }

    @Test func pivotLosesNothingSilently() {
        expectFailure(.contradiction, at: "pivot", #"{"version": 1, "select": ["region", "month", "amount"], "pivot": {"rows": ["region"], "column": "month", "value": "amount"}}"#)
        expectFailure(.outsideDomain, at: "pivot.values", #"{"version": 1, "select": ["date", "month", "amount"], "pivot": {"rows": ["date"], "column": "month", "value": "amount", "values": ["2026-01"]}}"#)
        expectFailure(.duplicateColumn, #"{"version": 1, "select": ["k", "t", "v"], "pivot": {"rows": ["k"], "column": "t", "value": "v"}}"#,
                      #"[{"k": 1, "t": "k", "v": 1}]"#)
        expectFailure(.unknownColumn, at: "calculate[0].column", months + #", "calculate": [{"as": "s", "op": "share", "column": "total"}]}"#)
    }

    @Test func outputChoosesAndRenames() throws {
        let result = try evaluate(#"{"version": 1, "groupBy": ["region"], "measures": [{"as": "n", "op": "count"}, {"as": "t", "op": "sum", "column": "amount"}], "output": [{"column": "t", "as": "value"}, "region"]}"#)
        #expect(result.columns.map(\.name) == ["value", "region"])
        #expect(lines(result) == ["67|North", "48.8|South"])
        expectFailure(.unknownColumn, at: "output[0]", #"{"version": 1, "select": ["region"], "output": ["amount"]}"#)
        expectFailure(.duplicateColumn, at: "output", #"{"version": 1, "select": ["region"], "output": ["region", "region"]}"#)
    }
}

@Suite("Conditions and arithmetic")
struct SourceExpressionTests {
    func amounts(_ conditions: String) throws -> [String] {
        try lines(evaluate(#"{"version": 1, "filter": \#(conditions), "select": ["amount"]}"#))
    }

    @Test func conditionsCombine() throws {
        #expect(try amounts(#"[{"any": [{"column": "amount", "op": "less", "value": 0.2}, {"column": "amount", "op": "greater", "value": 40}]}]"#) == ["48.50", "0.10"])
        #expect(try amounts(#"[{"any": [{"all": [{"column": "region", "op": "equals", "value": "North"}, {"column": "channel", "op": "equals", "value": "Partner"}]}, {"column": "date", "op": "equals", "value": "2026-02-28"}]}]"#) == ["12.00", "0.20"])
        #expect(try amounts(#"[{"not": {"column": "region", "op": "in", "values": ["North"]}}]"#) == ["48.50", "0.10", "0.20"])
        expectFailure(.contradiction, at: "filter[0].any", #"{"version": 1, "filter": [{"any": []}], "select": ["amount"]}"#)
        expectFailure(.unknownColumn, at: "filter[0].any[0].not.column", #"{"version": 1, "filter": [{"any": [{"not": {"column": "x", "op": "present"}}]}], "select": ["amount"]}"#)
        let having = try evaluate(#"{"version": 1, "groupBy": ["region", "channel"], "measures": [{"as": "t", "op": "sum", "column": "amount"}], "having": [{"any": [{"column": "t", "op": "greater", "value": 50}, {"column": "channel", "op": "equals", "value": "Partner"}]}]}"#)
        #expect(lines(having) == ["North|Direct|55", "North|Partner|12", "South|Partner|0.3"])
    }

    @Test func columnsAreCombinedExactly() throws {
        let rows = #"[{"price": 0.1, "n": 3}, {"price": 2.5, "n": 0}, {"price": 1}]"#
        let derive = ["add", "subtract", "multiply", "divide"].map { #"{"as": "\#($0)", "op": "\#($0)", "column": "price", "with": "n"}"# }.joined(separator: ",")
        let result = try evaluate(#"{"version": 1, "digits": 3, "derive": [\#(derive)], "select": ["add", "subtract", "multiply", "divide"]}"#, rows)
        #expect(lines(result) == ["3.1|-2.9|0.3|0.0333", "2.5|2.5|0|-", "-|-|-|-"])
        #expect(result.columns.map(\.isRounded) == [false, false, false, true])
        let revenue = try evaluate(#"{"version": 1, "derive": [{"as": "cents", "op": "multiply", "column": "amount", "with": 100}], "measures": [{"as": "t", "op": "sum", "column": "cents"}]}"#)
        #expect(lines(revenue) == ["11580"])
        #expect(revenue.columns[0].isAdditive == true && revenue.columns[0].unit == nil)
        expectFailure(.wrongType, at: "derive[0]", #"{"version": 1, "derive": [{"as": "x", "op": "add", "column": "amount", "with": "region"}], "select": ["x"]}"#)
    }

    @Test func partsThatRepeat() throws {
        let result = try evaluate(#"{"version": 1, "derive": [{"as": "m", "op": "date-part", "column": "date", "part": "month-of-year"}, {"as": "w", "op": "date-part", "column": "date", "part": "weekday"}, {"as": "h", "op": "date-part", "column": "date", "part": "hour"}], "select": ["m", "w", "h"]}"#,
                                  #"[{"date": "2026-12-24T23:04:00Z"}, {"date": "2024-02-29 00:10"}, {"date": "2026-01-04T07"}]"#)
        #expect(lines(result) == ["12|4|23", "2|4|0", "1|7|7"])
        expectFailure(.invalidDate, #"{"version": 1, "derive": [{"as": "h", "op": "date-part", "column": "date", "part": "hour"}], "select": ["h"]}"#)
    }

    @Test(arguments: [
        ("month", ["2025-11-30", "2026-02-01"], ["2025-11|1", "2025-12|0", "2026-01|0", "2026-02|1"]),
        ("quarter", ["2026-05-01", "2025-12-31"], ["2025-Q4|1", "2026-Q1|0", "2026-Q2|1"]),
        ("week", ["2020-12-20", "2021-01-12"], ["2020-W51|1", "2020-W52|0", "2020-W53|0", "2021-W01|0", "2021-W02|1"]),
        ("day", ["2024-02-28", "2024-03-01"], ["2024-02-28|1", "2024-02-29|0", "2024-03-01|1"]),
        ("year", ["2024-02-28", "2026-03-01"], ["2024|1", "2025|0", "2026|1"]),
        ("weekday", ["2026-12-24"], ["1|0", "2|0", "3|0", "4|1", "5|0", "6|0", "7|0"]),
    ]) func completedPeriodsHaveNoGaps(part: String, dates: [String], expected: [String]) throws {
        let rows = "[" + dates.map { #"{"date": "\#($0)"}"# }.joined(separator: ",") + "]"
        let result = try evaluate(#"{"version": 1, "derive": [{"as": "p", "op": "date-part", "column": "date", "part": "\#(part)"}], "groupBy": ["p"], "measures": [{"as": "n", "op": "count"}], "complete": ["p"]}"#, rows)
        #expect(lines(result) == expected)
    }
}

@Suite("Summaries")
struct SummaryTests {
    func summary(_ operations: [String], _ values: [String]) throws -> [String] {
        let measures = operations.enumerated().map { #"{"as": "m\#($0)", "column": "v", \#($1)}"# }.joined(separator: ",")
        let result = try evaluate(#"{"version": 1, "digits": 10, "measures": [\#(measures)]}"#,
                                  "[" + values.map { #"{"v": \#($0)}"# }.joined(separator: ",") + "]")
        return result.rows[0].values.map { $0?.description ?? "-" }
    }

    // The sample of R's documentation for quantile types; expected values from R's formulas by hand.
    @Test func quantilesSayHowTheyAreFound() throws {
        let quantiles = ["linear-r7", "weibull-r6", "inverse-cdf-r1"].flatMap { method in
            ["0.25", "0.5", "0.9", "0", "1"].map { #""op": "quantile", "probability": \#($0), "method": "\#(method)""# }
        }
        #expect(try summary(quantiles, ["15", "3", "5", "9"])
            == ["4.5", "7", "13.2", "3", "15", "3.5", "7", "15", "3", "15", "3", "5", "15", "3", "15"])
        #expect(try summary([#""op": "median""#], ["0.1", "0.2"]) == ["0.15"])
        #expect(try summary([#""op": "median""#], ["null"]) == ["-"])
        #expect(throws: PivotError.self) { try summary([#""op": "quantile", "probability": 1.1, "method": "linear-r7""#], ["1"]) }
        #expect(throws: PivotError.self) { try summary([#""op": "quantile", "probability": 1e-9999, "method": "linear-r7""#], ["1"]) }
    }

    @Test func spread() throws {
        let both = [#""op": "variance", "of": "population""#, #""op": "standard-deviation", "of": "population""#,
                    #""op": "variance", "of": "sample""#, #""op": "standard-deviation", "of": "sample""#]
        #expect(try summary(both, ["2", "4", "4", "4", "5", "5", "7", "9"]) == ["4", "2", "4.571428571", "2.138089935"])
        #expect(try summary(both, ["3"]) == ["0", "0", "-", "-"])
    }

    @Test func whiskersEndAtValues() throws {
        let whiskers = [#""op": "lower-whisker", "reach": 1.5, "method": "linear-r7""#, #""op": "upper-whisker", "reach": 1.5, "method": "linear-r7""#]
        #expect(try summary(whiskers, ["1", "10", "11", "12", "13", "14", "40"]) == ["10", "14"])
        #expect(try summary(whiskers, ["5"]) == ["5", "5"])
    }

    @Test func weightedMean() throws {
        let definition = #"{"version": 1, "measures": [{"as": "m", "op": "mean", "column": "rate", "weight": "people"}]}"#
        #expect(lines(try evaluate(definition, #"[{"rate": 0.5, "people": 10}, {"rate": 0.1, "people": 30}, {"people": 5}]"#)) == ["0.2"])
        expectFailure(.wrongType, at: "measures[0].weight", definition, #"[{"rate": 0.5}, {"rate": 1, "people": 1}]"#)
        expectFailure(.outsideDomain, at: "measures[0].weight", definition, #"[{"rate": 0.5, "people": -1}]"#)
        expectFailure(.contradiction, at: "measures[0].weight", #"{"version": 1, "measures": [{"as": "m", "op": "sum", "column": "amount", "weight": "amount"}]}"#)
    }
}

@Suite("Across rows")
struct AcrossRowsTests {
    let series = #"[{"s": "A", "x": 0, "amount": 50}, {"s": "A", "x": 1, "amount": 65}, {"s": "B", "x": 1, "amount": 160}, {"s": "B", "x": 0, "amount": 200}, {"s": "C", "x": 1, "amount": 3}]"#

    func calculate(_ calculation: String, _ rows: String? = nil, additive: Bool? = true) throws -> [String] {
        let result = try evaluate(#"{"version": 1, "digits": 6, "select": ["s", "x", "amount"], "calculate": [{"as": "r", "column": "amount", \#(calculation)}]}"#, rows ?? series, additive: additive)
        return result.rows.indices.map { result[$0, "r"]?.description ?? "-" }
    }

    @Test func ratiosToABase() throws {
        #expect(try calculate(#""op": "ratio", "to": "first", "within": ["s"], "order": ["x"]"#) == ["1", "1.3", "0.8", "1", "1"])
        #expect(try calculate(#""op": "ratio", "to": {"row": {"column": "x", "op": "equals", "value": 0}}, "within": ["s"]"#) == ["1", "1.3", "0.8", "1", "-"])
        #expect(try calculate(#""op": "ratio", "to": "previous", "within": ["s"], "order": ["x"]"#) == ["-", "1.3", "0.8", "-", "-"])
        #expect(try calculate(#""op": "difference", "to": {"column": "x"}"#) == ["50", "64", "159", "200", "2"])
        #expect(try calculate(#""op": "ratio", "to": {"column": "x"}"#) == ["-", "65", "160", "-", "3"])
        #expect(try calculate(#""op": "difference", "to": {"previous": 2}, "order": ["amount"]"#) == ["-", "62", "110", "135", "-"])
        #expect(throws: PivotError.self) { try calculate(#""op": "ratio", "to": {"row": {"column": "x", "op": "equals", "value": 1}}"#) }
    }

    @Test func movingWindows() throws {
        let rows = #"[{"s": 0, "x": 1, "amount": 1}, {"x": 2, "amount": 2}, {"x": 3, "amount": 6}, {"x": 4}, {"x": 5, "amount": 0.5}, {"x": 6, "amount": 1.5}]"#
        func window(_ text: String) throws -> [String] { try calculate(#""op": "window", "order": ["x"], \#(text)"#, rows) }
        #expect(try window(#""function": "mean", "preceding": 2"#) == ["-", "-", "3", "-", "-", "-"])
        #expect(try window(#""function": "mean", "preceding": 1, "following": 1, "partial": true"#) == ["1.5", "3", "4", "3.25", "1", "1"])
        #expect(try window(#""function": "sum", "preceding": 2, "partial": true"#) == ["1", "3", "9", "8", "6.5", "2"])
        #expect(try window(#""function": "count", "preceding": 2, "partial": true"#) == ["1", "2", "3", "2", "2", "2"])
        #expect(try window(#""function": "median", "preceding": 3, "partial": true"#) == ["1", "1.5", "2", "2", "2", "1.5"])
        #expect(try window(#""function": "min", "following": 1"#) == ["1", "2", "-", "-", "0.5", "-"])
        #expect(try window(#""function": "max", "following": 1"#) == ["2", "6", "-", "-", "1.5", "-"])
        #expect(throws: PivotError.self) { try calculate(#""op": "window", "function": "sum", "preceding": 1, "order": ["x"]"#, additive: false) }
        expectFailure(.contradiction, at: "calculate[0]", #"{"version": 1, "select": ["amount"], "calculate": [{"as": "w", "op": "window", "column": "amount", "function": "mean", "preceding": 2}]}"#)
    }

    @Test func commonScales() throws {
        #expect(try calculate(#""op": "normalize", "method": "min-max", "within": ["x"]"#) == ["0", "0.394904", "1", "1", "0"])
        #expect(try calculate(#""op": "normalize", "method": "largest", "within": ["s"]"#) == ["0.769231", "1", "0.8", "1", "1"])
        // One value, or none that differs, has no place between smallest and largest.
        #expect(try calculate(#""op": "normalize", "method": "min-max", "within": ["s"]"#) == ["0", "1", "0", "1", "-"])
        let z = #"[{"s": 1, "x": 1, "amount": 2}, {"s": 1, "x": 1, "amount": 4}, {"s": 1, "x": 1, "amount": 4}, {"s": 1, "x": 1, "amount": 4}, {"s": 1, "x": 1, "amount": 5}, {"s": 1, "x": 1, "amount": 5}, {"s": 1, "x": 1, "amount": 7}, {"s": 1, "x": 1, "amount": 9}]"#
        #expect(try calculate(#""op": "normalize", "method": "z-score", "of": "population""#, z) == ["-1.5", "-0.5", "-0.5", "-0.5", "0", "0", "1", "2"])
        #expect(try calculate(#""op": "normalize", "method": "z-score", "of": "sample""#, z)[0] == "-1.40312")
    }

    @Test func declaredScalesMayRunBackwards() throws {
        let domains = #""op": "normalize", "method": "domains", "within": ["s"], "domains": [{"for": ["A"], "zero": 0, "one": 100}, {"for": ["B"], "zero": 200, "one": 0}"#
        #expect(try calculate(domains + #", {"for": ["C"], "zero": 1, "one": 5}]"#) == ["0.5", "0.65", "0.2", "0", "0.5"])
        #expect(throws: PivotError.self) { try calculate(domains + "]") } // C has none
        #expect(throws: PivotError.self) { try calculate(domains + #", {"for": ["C"], "zero": 1, "one": 2}]"#) }
    }

    @Test func unitsAreAllocatedByTheLargestRemainder() throws {
        // Shares of 10: 1.05, 1.36, 3.35, 4.18, 0.06.
        #expect(try calculate(#""op": "allocate", "units": 10"#) == ["1", "2", "3", "4", "0"])
        let equal = #"[{"s": 1, "x": 1, "amount": 1}, {"s": 1, "x": 1, "amount": 1}, {"s": 1, "x": 1, "amount": 1}]"#
        #expect(try calculate(#""op": "allocate", "units": 10"#, equal) == ["4", "3", "3"])
        #expect(try calculate(#""op": "allocate", "unitSize": 20, "rounding": "nearest""#) == ["2", "3", "8", "10", "0"])
        #expect(try calculate(#""op": "allocate", "unitSize": 20, "rounding": "down""#) == ["2", "3", "8", "10", "0"])
        #expect(try calculate(#""op": "allocate", "unitSize": 20, "rounding": "up""#) == ["3", "4", "8", "10", "1"])
        #expect(throws: PivotError.self) { try calculate(#""op": "allocate", "unitSize": 20, "rounding": "exact""#) }
        #expect(throws: PivotError.self) { try calculate(#""op": "allocate", "units": 10"#, additive: false) }
        #expect(throws: PivotError.self) { try calculate(#""op": "allocate", "units": 10"#, #"[{"s": 1, "x": 1, "amount": -1}]"#) }
    }

    @Test func waffle() throws {
        let result = try evaluate("""
        {"version": 1, "groupBy": ["channel"], "measures": [{"as": "t", "op": "sum", "column": "amount"}],
         "calculate": [{"as": "cells", "op": "allocate", "column": "t", "units": 4}],
         "expand": {"by": "cells", "position": "p", "within": [], "grid": {"columns": 2}}, "output": ["row", "column", "channel"]}
        """, orders.replacing("48.50", with: "10"))
        #expect(lines(result) == ["0|0|Direct", "0|1|Direct", "1|0|Direct", "1|1|Partner"])
        #expect(result.rows[3].sourceRows == [2, 4, 5])
    }

    @Test func symbolsPerCategory() throws {
        let result = try evaluate(#"{"version": 1, "groupBy": ["region", "channel"], "measures": [{"as": "n", "op": "count"}], "expand": {"by": "n"}}"#)
        #expect(lines(result) == ["North|Direct|2|0", "North|Direct|2|1", "North|Partner|1|0", "South|Direct|1|0", "South|Partner|2|0", "South|Partner|2|1"])
        #expect(result.columns[2].isAdditive == false)
        expectFailure(.wrongType, at: "expand.by", #"{"version": 1, "select": ["amount"], "expand": {"by": "amount"}}"#)
        expectFailure(.limitExceeded, #"{"version": 1, "select": ["amount"], "expand": {"by": "amount"}}"#, #"[{"amount": 1e18}]"#)
    }

    func bricks(_ prices: [String], _ rule: String) throws -> [String] {
        let rows = "[" + prices.enumerated().map { #"{"t": \#($0), "p": \#($1)}"# }.joined(separator: ",") + "]"
        return try lines(evaluate(#"{"version": 1, "select": ["t", "p"], "sequence": {"column": "p", "order": ["t"], \#(rule)}}"#, rows))
    }

    @Test func levelsIgnoreTime() throws {
        // The example of the catalogue's contract for renko charts.
        #expect(try bricks(["10", "11", "14.5", "null", "10"], #""step": 2, "reversal": 1"#) == ["0|10|12", "1|12|14", "2|14|12", "3|12|10"])
        // Two steps to turn: the first brick down starts one below the last top.
        #expect(try bricks(["10", "14", "12", "10", "7", "12"], #""step": 2, "reversal": 2"#) == ["0|10|12", "1|12|14", "2|12|10", "3|10|8", "4|10|12"])
        #expect(try bricks(["10.3", "9.9"], #""step": 0.1, "reversal": 1, "start": 10.1"#) == ["0|10.1|10.2", "1|10.2|10.3", "2|10.3|10.2", "3|10.2|10.1", "4|10.1|10", "5|10|9.9"])
        #expect(try bricks(["10", "11"], #""step": 2, "reversal": 1"#).isEmpty)
        #expect(throws: PivotError.self) { try bricks(["0", "1e15"], #""step": 1, "reversal": 1"#) }
    }

    @Test func aSecondEvaluationLeadsBackToTheSource() throws {
        let first = try evaluate(#"{"version": 1, "groupBy": ["region", "channel"], "measures": [{"as": "t", "op": "sum", "column": "amount"}]}"#)
        let second = try PivotDefinition(groupBy: ["region"], measures: [.init("m", .max, of: "t")]).evaluate(PivotSource(first))
        #expect(second.rows.map(\.sourceRows) == [[0, 1], [2, 3]])
        #expect(second.columns[1].unit == "EUR")
        #expect(second.tracing(through: first).rows.map(\.sourceRows) == [[0, 1, 2], [3, 4, 5]])
    }
}
