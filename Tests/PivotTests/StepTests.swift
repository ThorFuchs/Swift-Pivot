// SPDX-License-Identifier: Apache-2.0
import Foundation
import JSON
import Testing
@testable import Pivot

@Suite("Steps before grouping")
struct DerivationTests {
    /// The values of one derived column.
    func derive(_ step: String, _ rows: String) throws -> [String] {
        try lines(evaluate(#"{"version": 1, "derive": [{"as": "r", \#(step)}], "select": ["r"]}"#, rows))
    }

    @Test func absolute() throws {
        #expect(try derive(#""op": "absolute", "column": "x""#, #"[{"x": -1.50}, {"x": 2}, {"x": null}, {"y": 1}]"#) == ["1.5", "2", "null", "-"])
    }

    @Test(arguments: [
        ("nearest", ["0", "0.2", "0.2", "-0.2", "0.4", "0.2"]), ("down", ["0", "0", "0.2", "-0.4", "0.2", "0.2"]),
        ("up", ["0.2", "0.2", "0.4", "-0.2", "0.4", "0.2"]),
    ]) func round(_ rounding: String, _ expected: [String]) throws {
        // 0.1 and 0.3 lie halfway: the even multiple wins.
        #expect(try derive(#""op": "round", "column": "x", "to": 0.2, "rounding": "\#(rounding)""#,
                           #"[{"x": 0.1}, {"x": 0.11}, {"x": 0.29}, {"x": -0.21}, {"x": 0.3}, {"x": 0.2}]"#) == expected)
    }

    @Test func roundingIsNoted() throws {
        let step = #"{"version": 1, "derive": [{"as": "r", "op": "round", "column": "amount", "to": 1, "rounding": "ROUNDING"}], "groupBy": ["r"], "measures": [{"as": "s", "op": "sum", "column": "r"}]}"#
        let result = try evaluate(step.replacingOccurrences(of: "ROUNDING", with: "nearest"), #"[{"amount": 2.5}]"#)
        #expect(lines(result) == ["2|2"])
        #expect(result.columns[1].isRounded && result.columns[1].unit == "EUR" && result.columns[1].isAdditive == true)
        expectFailure(.outsideDomain, at: "derive[0].rounding", step.replacingOccurrences(of: "ROUNDING", with: "exact"), #"[{"amount": 2.5}]"#)
        expectFailure(.contradiction, at: "derive[0].to",
                      #"{"version": 1, "derive": [{"as": "r", "op": "round", "column": "amount", "to": 0}], "select": ["r"]}"#)
    }

    @Test func daysSince() throws {
        #expect(try derive(#""op": "days-since", "column": "end", "with": "start""#,
                           #"[{"start": "2024-02-28", "end": "2024-03-01"}, {"start": "2026-01-01", "end": "2025-12-31T23:00:00Z"}, {"end": "2026-01-01"}]"#) == ["2", "-1", "-"])
        #expect(try derive(#""op": "days-since", "column": "d", "with": {"date": "1970-01-01"}"#, #"[{"d": "2026-12-26"}]"#) == ["20813"])
        expectFailure(.invalidDate, at: "derive[0].with.date",
                      #"{"version": 1, "derive": [{"as": "r", "op": "days-since", "column": "date", "with": {"date": "2026-02-30"}}], "select": ["r"]}"#)
    }

    @Test(arguments: [("day-of-month", "31"), ("day-of-year", "366"), ("week-of-year", "1")])
    func dateParts(_ part: String, _ expected: String) throws {
        #expect(try derive(#""op": "date-part", "column": "d", "part": "\#(part)""#, #"[{"d": "2024-12-31"}]"#) == [expected])
    }

    @Test func recode() throws {
        let rows = #"[{"m": 1}, {"m": 2.0}, {"m": 3}, {"m": null}]"#
        let values = #""op": "recode", "column": "m", "values": [{"from": [1], "as": "Jan"}, {"from": [2, "x"], "as": "Feb"}]"#
        #expect(try derive(values + #", "unlisted": {"as": "later"}"#, rows) == ["Jan", "Feb", "later", "null"])
        #expect(try derive(values + #", "unlisted": "keep""#, rows) == ["Jan", "Feb", "3", "null"])
        #expect(try derive(#""op": "recode", "column": "m", "values": [{"from": [null], "as": "none"}], "unlisted": "keep""#, #"[{"m": null}, {}, {"m": 1}]"#) == ["none", "none", "1"])
        expectFailure(.outsideDomain, #"{"version": 1, "derive": [{"as": "r", \#(values)}], "select": ["r"]}"#, rows)
        expectFailure(.contradiction, at: "derive[0].values[1].from",
                      #"{"version": 1, "derive": [{"as": "r", "op": "recode", "column": "m", "values": [{"from": [1], "as": 1}, {"from": [1.0], "as": 2}]}], "select": ["r"]}"#, rows)
    }

    @Test func joinAndNumber() throws {
        // Missing values and the separators around them are left out.
        #expect(try derive(#""op": "join", "column": "a", "with": ["b", "c"], "separator": "-""#,
                           #"[{"a": "x", "b": 1.50, "c": true}, {"a": null, "b": 2}, {}]"#) == ["x-1.5-true", "2", "-"])
        let lists = #"{"version": 1, "measures": [{"as": "l", "op": "list", "column": "c"}]}"#
        let list = try PivotSource(evaluate(lists, #"[{"c": "q"}, {"c": "p"}]"#))
        let joined = try PivotDefinition(derive: [.init("r", from: "l", .join(with: [], separator: ", "))], select: ["r"]).evaluate(list)
        #expect(lines(joined) == ["p, q"])
        #expect(try derive(#""op": "number", "column": "a""#, #"[{"a": "12.5"}, {"a": 3}, {}]"#) == ["12.5", "3", "-"])
        expectFailure(.wrongType, #"{"version": 1, "derive": [{"as": "r", "op": "number", "column": "a"}], "select": ["r"]}"#, #"[{"a": "1,5"}]"#)
    }
}

@Suite("Measures")
struct MeasureStepTests {
    @Test func aMeasureCanHaveItsOwnRows() throws {
        let result = try evaluate("""
        {"version": 1, "groupBy": ["region"], "measures": [
          {"as": "direct", "op": "sum", "column": "amount", "filter": [{"column": "channel", "op": "equals", "value": "Direct"}]},
          {"as": "large", "op": "count", "filter": [{"column": "amount", "op": "greater", "value": 40}]},
          {"as": "all", "op": "count"}]}
        """)
        #expect(lines(result) == ["North|55|0|3", "South|48.5|1|3"])
        #expect(result.filteredRows == 0 && result.rows[0].sourceRows == [0, 1, 2])
        expectFailure(.unknownColumn, at: "measures[0].filter[0].column",
                      #"{"version": 1, "measures": [{"as": "n", "op": "count", "filter": [{"column": "z", "op": "present"}]}]}"#)
    }

    func ends(_ rows: String) throws -> [String] {
        try lines(evaluate("""
        {"version": 1, "measures": [{"as": "open", "op": "first", "column": "x", "order": [{"column": "t"}]},
          {"as": "close", "op": "last", "column": "x", "order": [{"column": "t"}]}]}
        """, rows))
    }

    @Test func firstAndLast() throws {
        #expect(try ends(#"[{"t": 2, "x": "b"}, {"t": 3, "x": "c"}, {"t": 1, "x": "a"}]"#) == ["a|c"])
        // Without a value there is nothing to show, and without a place in the order a row comes after the others.
        #expect(try ends(#"[{"t": 0}, {"t": 2, "x": 5}, {"x": 9}, {"t": 4, "x": null}, {"t": 3, "x": 6}]"#) == ["5|6"])
        #expect(try ends("[]") == ["-|-"])
        #expect(try ends(#"[{"t": 1, "x": 5}, {"t": 1, "x": 5.0}]"#) == ["5|5"])
        #expect(throws: PivotError.self) { try ends(#"[{"t": 1, "x": 5}, {"t": 1, "x": 6}]"#) }
    }

    @Test func list() throws {
        let result = try evaluate(#"{"version": 1, "groupBy": ["region"], "measures": [{"as": "l", "op": "list", "column": "channel"}]}"#)
        #expect(result[0, "l"] == ["Direct", "Partner"])
        let mixed = try evaluate(#"{"version": 1, "measures": [{"as": "l", "op": "list", "column": "x"}]}"#, #"[{"x": 10}, {"x": 9}, {"x": 9.0}, {"x": null}]"#)
        #expect(mixed[0, "l"] == [9, 10])
    }
}

@Suite("Calculations on the result")
struct CalculationStepTests {
    func calculate(_ steps: String, _ rows: String, additive: Bool? = nil, digits: Int = 6) throws -> [String] {
        try lines(evaluate(#"{"version": 1, "digits": \#(digits), "select": ["amount"], "calculate": [\#(steps)], "output": ["r"]}"#, rows, additive: additive))
    }
    func order(_ step: String) -> String { #"{"as": "r", "column": "amount", "order": [{"column": "t"}], \#(step)}"# }
    func rows(_ values: String...) -> String {
        "[" + values.enumerated().map { #"{"t": \#($0), "amount": \#($1)}"# }.joined(separator: ", ") + "]"
    }
    func ordered(_ step: String, _ rows: String, additive: Bool? = nil, digits: Int = 6) throws -> [String] {
        try lines(evaluate(#"{"version": 1, "digits": \#(digits), "select": ["t", "amount"], "calculate": [\#(order(step))], "output": ["r"]}"#, rows, additive: additive))
    }

    @Test(arguments: [
        ("sum", ["3", "2", "-", "6"]), ("min", ["3", "-1", "-", "-1"]), ("max", ["3", "3", "-", "4"]),
        ("product", ["3", "-3", "-", "-12"]), ("share", ["0.5", "0.333333", "-", "1"]),
    ]) func cumulative(_ function: String, _ expected: [String]) throws {
        #expect(try ordered(#""op": "cumulative", "function": "\#(function)""#, rows("3", "-1", "null", "4")) == expected)
    }

    @Test func cumulativeShareEndsAtOne() throws {
        let result = try ordered(#""op": "cumulative", "function": "share""#, rows("1", "1", "1"), digits: 15)
        #expect(result == ["0.333333333333333", "0.666666666666667", "1"])
        expectFailure(.notAdditive, #"{"version": 1, "select": ["t", "amount"], "calculate": [\#(order(#""op": "cumulative", "function": "share""#))]}"#, rows("1"), additive: false)
        _ = try ordered(#""op": "cumulative", "function": "max""#, rows("1"), additive: false)
    }

    @Test(arguments: [
        ("skip", ["2", "1", "2", "4", "-"]), ("dense", ["2", "1", "2", "3", "-"]),
        ("mean", ["2.5", "1", "2.5", "4", "-"]), ("distinct", ["2", "1", "3", "4", "-"]),
    ]) func rank(_ ties: String, _ expected: [String]) throws {
        #expect(try calculate(#"{"as": "r", "op": "rank", "column": "amount", "ties": "\#(ties)"}"#, rows("5", "9", "5", "1", "null")) == expected)
    }

    @Test func rankFromTheSmallest() throws {
        #expect(try calculate(#"{"as": "r", "op": "rank", "column": "amount", "from": "smallest"}"#, rows("5", "9", "5", "1")) == ["2", "4", "2", "1"])
    }

    @Test func arithmeticOnColumns() throws {
        let result = try evaluate("""
        {"version": 1, "groupBy": ["region"], "measures": [{"as": "total", "op": "sum", "column": "amount"}, {"as": "n", "op": "count"}],
         "calculate": [{"as": "twice", "op": "add", "column": "total", "with": "total"}, {"as": "each", "op": "divide", "column": "total", "with": "n"},
           {"as": "down", "op": "subtract", "column": "n", "with": 5}, {"as": "size", "op": "absolute", "column": "down"}, {"as": "tens", "op": "round", "column": "total", "to": 10}], "digits": 4}
        """)
        #expect(lines(result) == ["North|67|3|134|22.33|-2|2|70", "South|48.8|3|97.6|16.27|-2|2|50"])
        #expect(result.columns.map(\.unit) == [nil, "EUR", nil, "EUR", nil, nil, nil, "EUR"])
        #expect(result.columns.map(\.isRounded) == [false, false, false, false, true, false, false, true])
    }

    @Test func binsHaveAMiddle() throws {
        let result = try evaluate("""
        {"version": 1, "derive": [{"as": "bin", "op": "bin", "column": "amount", "width": 5, "lower": "from", "upper": "to"}],
         "groupBy": ["bin"], "measures": [{"as": "n", "op": "count"}],
         "calculate": [{"as": "sum", "op": "add", "column": "from", "with": "to"}, {"as": "mid", "op": "divide", "column": "sum", "with": 2}], "output": ["mid", "n"]}
        """)
        #expect(lines(result) == ["17.5|1", "37.5|1", "12.5|1", "47.5|1", "2.5|2"])
    }

    @Test(arguments: [
        (#""method": "previous""#, ["-", "2", "2", "2", "8", "8"]), (#""method": "next""#, ["2", "2", "8", "8", "8", "-"]),
        (#""method": "linear""#, ["-", "2", "4", "6", "8", "-"]), (#""method": "value", "value": 0"#, ["0", "2", "0", "0", "8", "0"]),
    ]) func fill(_ method: String, _ expected: [String]) throws {
        #expect(try ordered(#""op": "fill", \#(method)"#, rows("null", "2", "null", "null", "8", "null")) == expected)
    }

    @Test func smooth() throws {
        #expect(try ordered(#""op": "smooth", "factor": 0.5"#, rows("8", "4", "null", "1")) == ["8", "6", "-", "3.5"])
        #expect(throws: PivotError.self) { try ordered(#""op": "smooth", "factor": 1.5"#, rows("8")) }
    }
}

@Suite("Large numbers")
struct LargeNumberTests {
    let largest = "170141183460469231731687303715884105727"

    @Test func integersOf128BitsPassThroughSwiftJSON() throws {
        let rows = "[{\"amount\": \(largest)}, {\"amount\": 1}, {\"amount\": -\(largest)}]"
        let result = try evaluate(#"{"version": 1, "measures": [{"as": "high", "op": "max", "column": "amount"}, {"as": "sum", "op": "sum", "column": "amount"}]}"#, rows)
        #expect(try result[0, "high"]?.numberValue?.integer(as: Int128.self) == .max)
        #expect(lines(result) == [largest + "|1"])
        let source = PivotSource(rows: [["n": .number(JSONNumber(integer: Int128.max))], ["n": 1]])
        let sum = try PivotDefinition(measures: [.init("s", .sum, of: "n")]).evaluate(source)
        // One more than Int128 holds.
        #expect(lines(sum) == ["170141183460469231731687303715884105728"])
    }

    @Test func thousandsOfDigits() throws {
        let nines = String(repeating: "9", count: 4_000)
        let result = try evaluate(#"{"version": 1, "measures": [{"as": "s", "op": "sum", "column": "amount"}]}"#, "[{\"amount\": \(nines)}, {\"amount\": 1}]")
        #expect(result[0, "s"]?.numberValue == (try JSONNumber(parsing: "1e4000")))
        let limit = String(repeating: "9", count: 4_096)
        expectFailure(.limitExceeded, #"{"version": 1, "measures": [{"as": "s", "op": "sum", "column": "amount"}]}"#, "[{\"amount\": \(limit)}, {\"amount\": 0.1}]")
    }
}

@Suite("JSON form of the steps")
struct StepFormTests {
    @Test func roundTrip() throws {
        let order = [PivotDefinition.SortKey("t")]
        let definition = PivotDefinition(
            derive: [
                .init("a", from: "x", .absolute), .init("b", from: "x", .round(to: 5, .down)), .init("c", from: "d", .daysSince(.column("e"))),
                .init("f", from: "d", .daysSince(.date("2026-01-01"))),
                .init("g", from: "x", .recode([.init([1, 2], as: "low"), .init([.null], as: 0)], unlisted: .value("high"))),
                .init("h", from: "x", .recode([.init([1], as: 2)], unlisted: .keep)), .init("i", from: "x", .join(with: ["a"], separator: ", ")),
                .init("j", from: "x", .number), .init("k", from: "d", .datePart(.weekOfYear)),
            ],
            groupBy: ["k"],
            measures: [.init("l", .first(by: order), of: "x"), .init("m", .last(by: order), of: "x"), .init("n", .list, of: "x", filter: [.init("x", .isPresent)])],
            calculate: [
                .init("o", .cumulative(.share), of: "l", order: order), .init("p", .rank(from: .smallest, ties: .mean), of: "l"),
                .init("q", .arithmetic(.multiply, .constant(2)), of: "l"), .init("r", .absolute, of: "l"), .init("s", .round(to: 1, .up), of: "l"),
                .init("t", .fill(.linear), of: "l", order: order), .init("u", .fill(.value(3)), of: "l"), .init("v", .smooth(factor: 1), of: "l", order: order),
            ])
        #expect(try PivotDefinition(json: definition.json) == definition)
        #expect(try PivotDefinition(json: JSON.parse(definition.json.description)) == definition)
    }
}
