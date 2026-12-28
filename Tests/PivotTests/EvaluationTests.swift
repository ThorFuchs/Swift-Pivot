// SPDX-License-Identifier: Apache-2.0
import JSON
import Testing
@testable import Pivot

@Suite("One table, several views")
struct ViewTests {
    @Test func groupedColumns() throws {
        let result = try evaluate("""
        {"version": 1, "groupBy": ["region", "channel"], "measures": [{"as": "total", "op": "sum", "column": "amount"}]}
        """)
        #expect(lines(result) == ["North|Direct|55", "North|Partner|12", "South|Direct|48.5", "South|Partner|0.3"])
        #expect(result.rows.map(\.sourceRows) == [[0, 1], [2], [3], [4, 5]])
        #expect(result.columns.map(\.unit) == [nil, nil, "EUR"])
        #expect(result.columns[2].isAdditive == true)
    }

    @Test func heatmap() throws {
        let result = try evaluate("""
        {"version": 1, "derive": [{"as": "period", "op": "date-part", "column": "date", "part": "month"}],
         "groupBy": ["region", "period"], "measures": [{"as": "total", "op": "sum", "column": "amount"}]}
        """)
        #expect(lines(result) == ["North|2026-01|31.9", "North|2026-02|35.1", "South|2026-01|48.5", "South|2026-02|0.3"])
        #expect(result.rows.map(\.sourceRows) == [[0, 2], [1], [3], [4, 5]])
    }

    @Test func histogram() throws {
        let result = try evaluate("""
        {"version": 1, "derive": [{"as": "bin", "op": "bin", "column": "amount", "edges": [0, 20, 40, 60, 80], "lower": "lower", "upper": "upper"}],
         "groupBy": ["bin"], "measures": [{"as": "count", "op": "count"}], "complete": ["bin"]}
        """)
        #expect(result.columns.map(\.name) == ["lower", "upper", "count"])
        #expect(result.columns.map(\.unit) == ["EUR", "EUR", nil])
        #expect(lines(result) == ["0|20|4", "20|40|1", "40|60|1", "60|80|0"])
        #expect(result.rows.map(\.sourceRows) == [[0, 2, 4, 5], [1], [3], []])
        #expect(try result.objects()[0] == ["lower": 0, "upper": 20, "count": 4])
    }
}

@Suite("Values")
struct ValueTests {
    let total = #"{"version": 1, "measures": [{"as": "n", "op": "count"}, {"as": "values", "op": "count", "column": "amount"}, {"as": "total", "op": "sum", "column": "amount"}, {"as": "mean", "op": "mean", "column": "amount"}, {"as": "low", "op": "min", "column": "amount"}, {"as": "high", "op": "max", "column": "amount"}, {"as": "distinct", "op": "count-distinct", "column": "amount"}]}"#

    @Test func decimalsAndLargeIntegersStayExact() throws {
        #expect(lines(try evaluate(total, #"[{"amount": 0.1}, {"amount": 0.2}]"#)) == ["2|2|0.3|0.15|0.1|0.2|2"])
        let sum = try evaluate(#"{"version": 1, "measures": [{"as": "total", "op": "sum", "column": "amount"}]}"#,
                               #"[{"amount": 9007199254740993}, {"amount": 1}, {"amount": 0.000000000000000001}]"#)
        #expect(lines(sum) == ["9007199254740994.000000000000000001"])
    }

    @Test func missingNullAndZeroDiffer() throws {
        #expect(lines(try evaluate(total, #"[{"amount": 0}, {"amount": null}, {}, {"amount": 4}]"#)) == ["4|2|4|2|0|4|2"])
        let groups = try evaluate(#"{"version": 1, "groupBy": ["amount"], "measures": [{"as": "n", "op": "count"}]}"#,
                                  #"[{"amount": 0}, {"amount": null}, {}, {"amount": 0.0}]"#)
        #expect(lines(groups) == ["0|2", "null|1", "-|1"])
    }

    @Test func emptyInput() throws {
        #expect(lines(try evaluate(total, "[]")) == ["0|0|-|-|-|-|0"])
        #expect(try evaluate(#"{"version": 1, "groupBy": ["region"], "measures": [{"as": "n", "op": "count"}]}"#, "[]").rows.isEmpty)
    }

    @Test func meansRoundOnlyWhereTheyMust() throws {
        let mean = #"{"version": 1, "digits": 5, "measures": [{"as": "mean", "op": "mean", "column": "amount"}]}"#
        let third = try evaluate(mean, #"[{"amount": 1}, {"amount": 1}, {"amount": 0}]"#)
        #expect(lines(third) == ["0.66667"])
        #expect(third.columns[0].isRounded)
        let half = try evaluate(mean, #"[{"amount": 1}, {"amount": 2}]"#)
        #expect(lines(half) == ["1.5"])
        #expect(!half.columns[0].isRounded)
        #expect(half.columns[0].isAdditive == false)
    }

    @Test func mixedTypesAreRefused() {
        expectFailure(.wrongType, total, #"[{"amount": 1}, {"amount": "2"}]"#)
        expectFailure(.wrongType, #"{"version": 1, "measures": [{"as": "m", "op": "max", "column": "amount"}]}"#,
                      #"[{"amount": 1}, {"amount": "2"}]"#)
    }

    @Test func textsHaveAnOrder() throws {
        let result = try evaluate(#"{"version": 1, "measures": [{"as": "first", "op": "min", "column": "date"}, {"as": "last", "op": "max", "column": "date"}]}"#)
        #expect(lines(result) == ["2026-01-05|2026-02-28"])
    }

    @Test func hugeExponentsAreRefused() {
        expectFailure(.limitExceeded, total, #"[{"amount": 1e99999}, {"amount": 1}]"#)
    }

    @Test func ratiosAreNotSummed() throws {
        expectFailure(.notAdditive, at: "measures[0]",
                      #"{"version": 1, "measures": [{"as": "t", "op": "sum", "column": "amount"}]}"#, additive: false)
        let unknown = try evaluate(#"{"version": 1, "measures": [{"as": "t", "op": "sum", "column": "amount"}]}"#, additive: nil)
        #expect(unknown.columns[0].isAdditive == nil)
    }
}

@Suite("Filter and derive")
struct SourceStepTests {
    func amounts(_ conditions: String) throws -> [String] {
        try lines(evaluate(#"{"version": 1, "filter": \#(conditions), "select": ["amount"]}"#))
    }

    // `select` passes the numbers on as they were written.
    @Test func conditions() throws {
        #expect(try amounts(#"[{"column": "amount", "op": "at-least", "value": 19.9}]"#) == ["19.90", "35.10", "48.50"])
        #expect(try amounts(#"[{"column": "amount", "op": "greater", "value": 19.90}, {"column": "amount", "op": "less", "value": 48.5}]"#) == ["35.10"])
        #expect(try amounts(#"[{"column": "region", "op": "in", "values": ["South"]}, {"column": "amount", "op": "at-most", "value": 0.1}]"#) == ["0.10"])
        #expect(try amounts(#"[{"column": "date", "op": "at-least", "value": "2026-02-11"}]"#) == ["35.10", "0.20"])
        #expect(try amounts(#"[{"column": "channel", "op": "not-equals", "value": "Direct"}]"#).count == 3)
        #expect(try amounts(#"[{"column": "amount", "op": "missing"}]"#).isEmpty)
        #expect(try amounts(#"[{"column": "amount", "op": "present"}]"#).count == 6)
        expectFailure(.wrongType, #"{"version": 1, "filter": [{"column": "region", "op": "less", "value": 3}], "select": ["amount"]}"#)
    }

    @Test func textsThatContainAText() throws {
        func names(_ members: String) throws -> [String] {
            try lines(evaluate(#"{"version": 1, "filter": [{"column": "a", "op": "contains", \#(members)}], "select": ["n"]}"#, """
                [{"n": 1, "a": "Süd-Ost"}, {"n": 2, "a": "SÜD"}, {"n": 3, "a": "Su\u{308}d"}, {"n": 4, "a": ""}, {"n": 5, "a": null}, {"n": 6},
                 {"n": 7, "a": "100 %"}, {"n": 8, "a": "Straße"}, {"n": 9, "a": "İZMİR"}, {"n": 10, "a": "😀ΟΔΟΣ"}]
                """))
        }
        #expect(try names(#""value": "Süd""#) == ["1"])
        #expect(try names(#""value": "süd", "ignoreCase": true"#) == ["1", "2"])
        #expect(try names(#""value": "süd", "ignoreCase": false"#).isEmpty)
        #expect(try names(#""value": "%""#) == ["7"])
        #expect(try names(#""value": "_""#).isEmpty)
        #expect(try names(#""value": "STRASSE", "ignoreCase": true"#).isEmpty)
        #expect(try names(#""value": "izmir", "ignoreCase": true"#) == ["9"])
        // The last Σ of a word is σ too, letter by letter.
        #expect(try names(#""value": "δοσ", "ignoreCase": true"#) == ["10"])
        #expect(try names(#""value": """#) == ["1", "2", "3", "4", "7", "8", "9", "10"])
        expectFailure(.wrongType, #"{"version": 1, "filter": [{"column": "amount", "op": "contains", "value": "1"}], "select": ["amount"]}"#)
        expectFailure(.malformedDefinition, #"{"version": 1, "filter": [{"column": "region", "op": "contains", "value": 1}], "select": ["amount"]}"#)
    }

    @Test func filteredRowsAreCounted() throws {
        let result = try evaluate(#"{"version": 1, "filter": [{"column": "region", "op": "equals", "value": "South"}], "measures": [{"as": "n", "op": "count"}]}"#)
        #expect(lines(result) == ["3"])
        #expect(result.filteredRows == 3)
        #expect(result.rows[0].sourceRows == [3, 4, 5])
    }

    func bins(_ bins: String, _ values: String) throws -> [String] {
        try lines(evaluate(#"{"version": 1, "derive": [{"as": "b", "op": "bin", "column": "amount", \#(bins)}], "groupBy": ["b"], "measures": [{"as": "n", "op": "count"}], "complete": ["b"]}"#, values))
    }

    @Test func edgesBelongToOneBin() throws {
        let values = #"[{"amount": 0}, {"amount": 10}, {"amount": 20}]"#
        #expect(try bins(#""edges": [0, 10, 20]"#, values) == ["0|10|1", "10|20|2"])
        #expect(try bins(#""edges": [0, 10, 20], "closure": "left-open-right-closed-first-closed""#, values) == ["0|10|2", "10|20|1"])
        #expect(try bins(#""width": 10"#, values) == ["0|10|1", "10|20|1", "20|30|1"])
        #expect(try bins(#""width": 10, "closure": "left-open-right-closed-first-closed""#, values) == ["-10|0|1", "0|10|1", "10|20|1"])
    }

    @Test func equalBinsStayExactBelowZero() throws {
        #expect(try bins(#""width": 0.1"#, #"[{"amount": 0.3}, {"amount": -0.05}]"#)
            == ["-0.1|0|1", "0|0.1|0", "0.1|0.2|0", "0.2|0.3|0", "0.3|0.4|1"])
        #expect(try bins(#""width": 5, "origin": 2"#, #"[{"amount": 1}, {"amount": 2}]"#) == ["-3|2|1", "2|7|1"])
    }

    @Test func valuesOutsideTheEdges() throws {
        expectFailure(.outsideDomain, at: "derive[0]", #"{"version": 1, "derive": [{"as": "b", "op": "bin", "column": "amount", "edges": [0, 20]}], "groupBy": ["b"]}"#)
        let result = try evaluate(#"{"version": 1, "derive": [{"as": "b", "op": "bin", "column": "amount", "edges": [0, 20], "outside": "drop"}], "groupBy": ["b"], "measures": [{"as": "n", "op": "count"}]}"#)
        #expect(lines(result) == ["0|20|4"])
        #expect(result.rowsOutsideBins == 2)
    }

    @Test func aGapBetweenBinsCannotExhaustMemory() {
        expectFailure(.limitExceeded, #"{"version": 1, "derive": [{"as": "b", "op": "bin", "column": "amount", "width": 1}], "groupBy": ["b"], "complete": ["b"]}"#,
                      #"[{"amount": 0}, {"amount": 1e15}]"#)
    }

    @Test(arguments: [
        ("2026-01-31", "2026|2026-Q1|2026-01|2026-W05|2026-01-31"),
        ("2024-12-30", "2024|2024-Q4|2024-12|2025-W01|2024-12-30"),
        ("2021-01-03", "2021|2021-Q1|2021-01|2020-W53|2021-01-03"),
        ("2024-02-29T23:59:00-05:00", "2024|2024-Q1|2024-02|2024-W09|2024-02-29"),
    ]) func dateParts(date: String, expected: String) throws {
        let parts = ["year", "quarter", "month", "week", "day"]
        let derive = parts.map { #"{"as": "\#($0)", "op": "date-part", "column": "date", "part": "\#($0)"}"# }.joined(separator: ",")
        let result = try evaluate(#"{"version": 1, "derive": [\#(derive)], "select": ["year", "quarter", "month", "week", "day"]}"#,
                                  #"[{"date": "\#(date)"}]"#)
        #expect(lines(result) == [expected])
    }

    @Test(arguments: ["2026-02-29", "2026-13-01", "26-01-01", "2026-01", "yesterday", "2026-01-01x"])
    func impossibleDates(date: String) {
        expectFailure(.invalidDate, #"{"version": 1, "derive": [{"as": "m", "op": "date-part", "column": "date", "part": "month"}], "groupBy": ["m"]}"#,
                      #"[{"date": "\#(date)"}]"#)
    }
}

@Suite("Steps on the result")
struct ResultStepTests {
    @Test func completingAGrid() throws {
        let rows = #"[{"region": "S", "channel": "b", "amount": 1}, {"region": "N", "channel": "a", "amount": 2}]"#
        let measures = #""measures": [{"as": "n", "op": "count"}, {"as": "t", "op": "sum", "column": "amount"}]"#
        #expect(lines(try evaluate(#"{"version": 1, "groupBy": ["region", "channel"], \#(measures), "complete": [{"column": "region", "values": ["N", "S"]}, "channel"]}"#, rows))
            == ["N|b|0|-", "N|a|1|2", "S|b|1|1", "S|a|0|-"])
        // Only the channel is completed: within the regions that occur.
        #expect(lines(try evaluate(#"{"version": 1, "groupBy": ["region", "channel"], "measures": [{"as": "t", "op": "sum", "column": "amount", "empty": 0}], "complete": ["channel"]}"#, rows))
            == ["S|b|1", "S|a|0", "N|b|0", "N|a|2"])
        expectFailure(.outsideDomain, #"{"version": 1, "groupBy": ["region"], "complete": [{"column": "region", "values": ["N"]}]}"#, rows)
    }

    @Test func shares() throws {
        let result = try evaluate("""
        {"version": 1, "digits": 4, "groupBy": ["region", "channel"], "measures": [{"as": "n", "op": "count"}],
         "calculate": [{"as": "whole", "op": "share", "column": "n"}, {"as": "part", "op": "share", "column": "n", "within": ["region"]}]}
        """)
        #expect(lines(result) == ["North|Direct|2|0.3333|0.6667", "North|Partner|1|0.1667|0.3333",
                                  "South|Direct|1|0.1667|0.3333", "South|Partner|2|0.3333|0.6667"])
        #expect(result.columns[3].isAdditive == true)
        #expect(result.columns[4].isAdditive == false)
        expectFailure(.notAdditive, #"{"version": 1, "groupBy": ["region"], "measures": [{"as": "m", "op": "mean", "column": "amount"}], "calculate": [{"as": "s", "op": "share", "column": "m"}]}"#)
    }

    @Test func runningTotalsDifferencesAndRanks() throws {
        let rows = #"[{"t": 3, "amount": 5}, {"t": 1, "amount": 2}, {"t": 2}, {"t": 4, "amount": 5}]"#
        let result = try evaluate("""
        {"version": 1, "select": ["t", "amount"], "sort": ["t"],
         "calculate": [{"as": "sum", "op": "cumulative", "column": "amount", "order": ["t"]},
                       {"as": "change", "op": "difference", "column": "amount", "order": ["t"]},
                       {"as": "rank", "op": "rank", "column": "amount"}]}
        """, rows)
        #expect(lines(result) == ["1|2|2|-|3", "2|-|-|-|-", "3|5|7|-|1", "4|5|12|0|1"])
    }

    @Test func topKeepsSharesOfTheWhole() throws {
        let rows = #"[{"p": "a", "amount": 5}, {"p": "b", "amount": 1}, {"p": "c", "amount": 3}, {"p": "d", "amount": 1}]"#
        let steps = #""groupBy": ["p"], "measures": [{"as": "t", "op": "sum", "column": "amount"}, {"as": "m", "op": "mean", "column": "amount"}], "calculate": [{"as": "s", "op": "share", "column": "t"}]"#
        #expect(lines(try evaluate(#"{"version": 1, \#(steps), "top": {"column": "p", "count": 2, "by": "t"}}"#, rows))
            == ["a|5|5|0.5", "c|3|3|0.3"])
        let gathered = try evaluate(#"{"version": 1, \#(steps), "top": {"column": "p", "count": 2, "by": "t", "others": "Other"}}"#, rows)
        #expect(lines(gathered) == ["a|5|5|0.5", "Other|2|1|0.2", "c|3|3|0.3"])
        #expect(gathered.rows[1].sourceRows == [1, 3])
        expectFailure(.contradiction, at: "top.others", #"{"version": 1, \#(steps), "top": {"column": "p", "count": 1, "by": "t", "others": "b"}}"#, rows)
    }

    @Test func topRanksMembersAcrossTheOtherDimension() throws {
        let result = try evaluate("""
        {"version": 1, "groupBy": ["region", "channel"], "measures": [{"as": "t", "op": "sum", "column": "amount"}],
         "top": {"column": "channel", "count": 1, "by": "t"}}
        """)
        #expect(lines(result) == ["North|Direct|55", "South|Direct|48.5"])
    }

    @Test func sortingAndLimits() throws {
        let rows = #"[{"p": "b", "amount": 1}, {"p": "x"}, {"p": "a", "amount": 1}, {"p": "c", "amount": 10}]"#
        #expect(lines(try evaluate(#"{"version": 1, "select": ["p", "amount"], "sort": [{"column": "amount", "order": "descending"}, "p"]}"#, rows))
            == ["c|10", "a|1", "b|1", "x|-"])
        #expect(lines(try evaluate(#"{"version": 1, "select": ["p"], "sort": ["p"], "limit": 2}"#, rows)) == ["a", "b"])
        expectFailure(.contradiction, at: "limit", #"{"version": 1, "select": ["p"], "limit": 2}"#, rows)
    }

    @Test func having() throws {
        let result = try evaluate(#"{"version": 1, "groupBy": ["region"], "measures": [{"as": "t", "op": "sum", "column": "amount"}], "having": [{"column": "t", "op": "greater", "value": 50}]}"#)
        #expect(lines(result) == ["North|67"])
    }
}

@Suite("Definition")
struct DefinitionTests {
    static let full = """
    {"version": 1, "digits": 12,
     "filter": [{"column": "a", "op": "in", "values": [1, "x"]}, {"column": "a", "op": "present"}],
     "derive": [{"as": "b", "op": "bin", "column": "a", "width": 0.1, "origin": 0.05, "closure": "left-open-right-closed-first-closed", "outside": "drop", "lower": "x0", "upper": "x1"},
                {"as": "w", "op": "date-part", "column": "d", "part": "week"}],
     "groupBy": ["b", "w"], "measures": [{"as": "n", "op": "count-distinct", "column": "c", "empty": 0}],
     "complete": ["b", {"column": "w", "values": ["2026-W01"]}],
     "calculate": [{"as": "s", "op": "cumulative", "column": "n", "within": ["b"], "order": [{"column": "w", "order": "descending"}]}],
     "having": [{"column": "s", "op": "at-most", "value": 1e2}],
     "top": {"column": "w", "count": 3, "by": "n"}, "sort": ["w"], "limit": 10}
    """

    @Test func jsonRoundTrip() throws {
        let json = try JSON.parse(Self.full)
        let definition = try PivotDefinition(json: json)
        #expect(definition.json == json)
        #expect(try PivotDefinition(json: definition.json) == definition)
    }

    /// Every form of every step, so that nothing is lost between Swift and JSON.
    static let steps = [
        #"{"version": 1, "unpivot": {"columns": ["a", {"column": "b", "as": 1}], "name": "n", "value": "v"}, "filter": [{"any": [{"column": "n", "op": "equals", "value": "a"}, {"all": [{"not": {"column": "v", "op": "missing"}}]}]}], "select": ["n"], "output": ["n", {"column": "n", "as": "m"}]}"#,
        #"{"version": 1, "derive": [{"as": "p", "op": "multiply", "column": "a", "with": "b"}, {"as": "q", "op": "subtract", "column": "a", "with": 1.5}, {"as": "h", "op": "date-part", "column": "d", "part": "month-of-year"}], "select": ["p"]}"#,
        #"{"version": 1, "measures": [{"as": "a", "op": "median", "column": "v"}, {"as": "b", "op": "quantile", "column": "v", "probability": 0.9, "method": "weibull-r6"}, {"as": "c", "op": "standard-deviation", "column": "v", "of": "sample"}, {"as": "d", "op": "variance", "column": "v", "of": "population"}, {"as": "e", "op": "lower-whisker", "column": "v", "reach": 1.5, "method": "linear-r7"}, {"as": "f", "op": "upper-whisker", "column": "v", "reach": 1.5, "method": "inverse-cdf-r1"}, {"as": "g", "op": "mean", "column": "v", "weight": "w"}]}"#,
        #"{"version": 1, "select": ["g", "t", "v"], "pivot": {"rows": ["g"], "column": "t", "value": "v", "values": ["x", {"value": 2025, "as": "before"}]}, "expand": {"by": "x", "position": "p", "within": [], "grid": {"columns": 10, "row": "r", "column": "c"}}}"#,
        #"{"version": 1, "select": ["g", "t", "v"], "calculate": [{"as": "a", "op": "ratio", "column": "v", "to": "first", "within": ["g"], "order": ["t"]}, {"as": "b", "op": "ratio", "column": "v", "to": {"row": {"column": "t", "op": "equals", "value": 0}}}, {"as": "c", "op": "difference", "column": "v", "to": {"previous": 12}, "order": ["t"]}, {"as": "d", "op": "difference", "column": "v", "to": {"column": "t"}}, {"as": "e", "op": "difference", "column": "v", "order": ["t"]}, {"as": "f", "op": "ratio", "column": "v", "to": "previous", "order": ["t"]}]}"#,
        #"{"version": 1, "select": ["g", "t", "v"], "calculate": [{"as": "a", "op": "window", "column": "v", "function": "median", "preceding": 3, "following": 3, "partial": true, "order": ["t"]}, {"as": "b", "op": "normalize", "column": "v", "method": "min-max"}, {"as": "c", "op": "normalize", "column": "v", "method": "largest"}, {"as": "d", "op": "normalize", "column": "v", "method": "z-score", "of": "population"}, {"as": "e", "op": "normalize", "column": "v", "method": "domains", "domains": [{"for": ["x"], "zero": 10, "one": 0}], "within": ["g"]}, {"as": "f", "op": "allocate", "column": "v", "units": 100}, {"as": "h", "op": "allocate", "column": "v", "unitSize": 5, "rounding": "nearest"}]}"#,
        #"{"version": 1, "select": ["g", "t", "v"], "sequence": {"column": "v", "within": ["g"], "order": ["t"], "step": 2, "reversal": 2, "start": 10, "index": "i", "open": "o", "close": "c"}}"#,
    ]

    @Test(arguments: steps) func everyStepSurvivesJSON(text: String) throws {
        let json = try JSON.parse(text)
        #expect(try PivotDefinition(json: json).json == json)
    }

    @Test(arguments: [
        (#"{"version": 2, "groupBy": ["region"]}"#, "version"),
        (#"{"version": 1, "groupby": ["region"]}"#, "groupby"),
        (#"{"version": 1, "measures": [{"as": "m", "op": "mode", "column": "amount"}]}"#, "measures[0].op"),
        (#"{"version": 1, "measures": [{"as": "m", "op": "count", "colum": "amount"}]}"#, "measures[0].colum"),
        (#"{"version": 1, "derive": [{"as": "b", "op": "bin", "column": "amount", "edges": [0, "1"]}]}"#, "derive[0].edges[1]"),
        (#"{"version": 1, "measures": [{"as": "m", "op": "quantile", "column": "amount", "probability": 0.5}]}"#, "measures[0].method"),
        (#"{"version": 1, "measures": [{"as": "m", "op": "variance", "column": "amount"}]}"#, "measures[0].of"),
        (#"{"version": 1, "filter": [{"any": [{"column": "region", "op": "is"}]}], "select": ["region"]}"#, "filter[0].any[0].op"),
        (#"{"version": 1, "filter": [{"any": [], "column": "region"}], "select": ["region"]}"#, "filter[0].column"),
        (#"{"version": 1, "select": ["amount"], "calculate": [{"as": "r", "op": "ratio", "column": "amount"}]}"#, "calculate[0].to"),
        (#"{"version": 1, "select": ["amount"], "calculate": [{"as": "r", "op": "allocate", "column": "amount", "unitSize": 1}]}"#, "calculate[0].rounding"),
    ]) func malformedDefinitionsNameTheSpot(definition: String, path: String) {
        expectFailure(.malformedDefinition, at: path, definition)
    }

    @Test func contradictions() {
        expectFailure(.contradiction, #"{"version": 1}"#)
        expectFailure(.contradiction, #"{"version": 1, "select": ["region"], "groupBy": ["region"]}"#)
        expectFailure(.unknownColumn, at: "groupBy[0]", #"{"version": 1, "groupBy": ["regoin"]}"#)
        expectFailure(.duplicateColumn, #"{"version": 1, "groupBy": ["region"], "measures": [{"as": "region", "op": "count"}]}"#)
        expectFailure(.duplicateColumn, #"{"version": 1, "derive": [{"as": "region", "op": "date-part", "column": "date", "part": "day"}], "groupBy": ["region"]}"#)
        expectFailure(.contradiction, #"{"version": 1, "derive": [{"as": "b", "op": "bin", "column": "amount", "edges": [1, 1]}], "groupBy": ["b"]}"#)
        expectFailure(.unknownColumn, #"{"version": 1, "groupBy": ["region"], "sort": ["amount"]}"#)
    }
}
