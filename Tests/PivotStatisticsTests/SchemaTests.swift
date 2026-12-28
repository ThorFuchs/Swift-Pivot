// SPDX-License-Identifier: Apache-2.0
import Foundation
import JSON
import JSONSchema
import Pivot
import PivotStatistics
import Testing

/// Schema/pipeline.schema.json and the parser have to accept the same definitions.
@Suite("JSON Schema")
struct SchemaTests {
    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let plan = try! JSONSchemaCompiler().compile(
        JSONSchemaDocument(JSON.parse(String(contentsOf: root.appending(path: "Schema/pipeline.schema.json"), encoding: .utf8))))

    static func fitsSchema(_ json: JSON) throws -> Bool { try JSONSchemaValidator(options: .init(output: .flag, diagnosticPolicy: .bestEffort)).validate(json, against: plan).isValid }

    static func isRead(_ json: JSON) -> Bool { (try? PivotPipeline(json: json)) != nil }

    /// Every operation in every form.
    static let everyForm: [String] = [
        #"{"pivot": {"version": 1, "unpivot": {"columns": ["a", {"column": "b", "as": [1]}], "name": "n", "value": "v"}, "filter": [{"any": [{"column": "n", "op": "equals", "value": "a"}, {"all": [{"not": {"column": "v", "op": "missing"}}]}]}, {"column": "v", "op": "in", "values": [1]}, {"column": "v", "op": "contains", "value": "a"}, {"column": "v", "op": "contains", "value": "", "ignoreCase": true}], "select": ["n"], "output": ["n", {"column": "n", "as": "m"}], "digits": 9}}"#,
        #"{"pivot": {"derive": [{"as": "a", "op": "bin", "column": "x", "edges": [0, 1]}, {"as": "b", "op": "bin", "column": "x", "width": 1, "origin": 2, "closure": "left-open-right-closed-first-closed", "outside": "drop", "lower": "l", "upper": "u"}, {"as": "c", "op": "date-part", "column": "d", "part": "week-of-year"}, {"as": "e", "op": "add", "column": "x", "with": "y"}, {"as": "f", "op": "divide", "column": "x", "with": 2}, {"as": "g", "op": "absolute", "column": "x"}, {"as": "h", "op": "round", "column": "x", "to": 5, "rounding": "up"}, {"as": "i", "op": "days-since", "column": "d", "with": {"date": "2026-01-01"}}, {"as": "j", "op": "days-since", "column": "d", "with": "e"}]}}"#,
        #"{"pivot": {"derive": [{"as": "a", "op": "recode", "column": "x", "values": [{"from": [1, null], "as": "one"}], "unlisted": {"as": null}}, {"as": "b", "op": "recode", "column": "x", "values": [], "unlisted": "keep"}, {"as": "c", "op": "join", "column": "x", "with": ["y"], "separator": ""}, {"as": "d", "op": "number", "column": "x"}]}}"#,
        #"{"pivot": {"groupBy": ["g"], "measures": [{"as": "a", "op": "count"}, {"as": "b", "op": "count", "column": "x"}, {"as": "c", "op": "count-distinct", "column": "x"}, {"as": "d", "op": "sum", "column": "x", "empty": 0, "filter": [{"column": "x", "op": "present"}]}, {"as": "e", "op": "mean", "column": "x", "weight": "w"}, {"as": "f", "op": "min", "column": "x"}, {"as": "g", "op": "max", "column": "x"}, {"as": "h", "op": "first", "column": "x", "order": ["t"]}, {"as": "i", "op": "last", "column": "x", "order": [{"column": "t", "order": "descending"}]}, {"as": "j", "op": "list", "column": "x"}]}}"#,
        #"{"pivot": {"measures": [{"as": "a", "op": "median", "column": "x"}, {"as": "b", "op": "quantile", "column": "x", "probability": 0.9, "method": "weibull-r6"}, {"as": "c", "op": "variance", "column": "x", "of": "sample"}, {"as": "d", "op": "standard-deviation", "column": "x", "of": "population"}, {"as": "e", "op": "lower-whisker", "column": "x", "reach": 1.5, "method": "linear-r7"}, {"as": "f", "op": "upper-whisker", "column": "x", "reach": 1.5, "method": "inverse-cdf-r1"}]}}"#,
        #"{"pivot": {"complete": ["a", {"column": "b", "values": [1, "x"]}], "pivot": {"rows": ["g"], "column": "t", "value": "v", "values": ["x", {"value": 2025, "as": "before"}]}, "having": [{"column": "x", "op": "less", "value": 1}], "top": {"column": "g", "count": 3, "by": "v", "others": "rest"}, "sort": ["a", {"column": "b"}], "limit": 5}}"#,
        #"{"pivot": {"calculate": [{"as": "a", "op": "share", "column": "x", "within": ["g"]}, {"as": "b", "op": "cumulative", "column": "x", "function": "product", "order": ["t"]}, {"as": "c", "op": "rank", "column": "x", "from": "smallest", "ties": "dense"}, {"as": "d", "op": "difference", "column": "x"}, {"as": "e", "op": "ratio", "column": "x", "to": "first"}, {"as": "f", "op": "ratio", "column": "x", "to": {"previous": 12}}, {"as": "g", "op": "difference", "column": "x", "to": {"row": {"column": "t", "op": "equals", "value": 1}}}, {"as": "h", "op": "ratio", "column": "x", "to": {"column": "y"}}]}}"#,
        #"{"pivot": {"calculate": [{"as": "a", "op": "window", "column": "x", "function": "median", "preceding": 3, "following": 1, "partial": true}, {"as": "b", "op": "normalize", "column": "x", "method": "min-max"}, {"as": "c", "op": "normalize", "column": "x", "method": "largest"}, {"as": "d", "op": "normalize", "column": "x", "method": "z-score", "of": "sample"}, {"as": "e", "op": "normalize", "column": "x", "method": "domains", "domains": [{"for": ["x"], "zero": 10, "one": 0}]}, {"as": "f", "op": "allocate", "column": "x", "units": 100}, {"as": "g", "op": "allocate", "column": "x", "unitSize": 5, "rounding": "nearest"}]}}"#,
        #"{"pivot": {"calculate": [{"as": "a", "op": "multiply", "column": "x", "with": "y"}, {"as": "b", "op": "subtract", "column": "x", "with": 1}, {"as": "c", "op": "absolute", "column": "x"}, {"as": "d", "op": "round", "column": "x", "to": 5}, {"as": "e", "op": "fill", "column": "x", "method": "previous", "order": ["t"]}, {"as": "f", "op": "fill", "column": "x", "method": "next"}, {"as": "g", "op": "fill", "column": "x", "method": "linear"}, {"as": "h", "op": "fill", "column": "x", "method": "value", "value": 0}, {"as": "i", "op": "smooth", "column": "x", "factor": 0.5}]}}"#,
        #"{"pivot": {"sequence": {"column": "v", "within": ["g"], "order": ["t"], "step": 2, "reversal": 2, "start": 10, "index": "i", "open": "o", "close": "c"}, "expand": {"by": "x", "position": "p", "within": [], "grid": {"columns": 10, "row": "r", "column": "c"}}}}"#,
        #"{"statistics": {"op": "density", "column": "v", "weight": "w", "bandwidth": 0.5, "points": 10, "from": 0, "to": 1, "reference": "normal", "within": ["g"], "output": ["x", {"column": "density", "as": "d"}], "digits": 6}}"#,
        #"{"statistics": {"version": 1, "op": "density", "x": "a", "y": "b", "weight": "w", "bandwidth": {"x": 1, "y": 2}, "points": 10}}"#,
        #"{"statistics": {"op": "density", "x": "a", "y": "b", "bandwidth": "scott"}}"#,
        #"{"statistics": {"op": "interval", "column": "v", "method": "mean-t", "level": 0.95}}"#,
        #"{"statistics": {"op": "interval", "column": "v", "method": "median-bootstrap", "resamples": 100, "seed": 18446744073709551615, "level": 0.95}}"#,
        #"{"statistics": {"op": "regression", "x": "a", "y": "b", "degree": 2, "at": [1, 2.5], "band": "prediction", "level": 0.8}}"#,
        #"{"statistics": {"op": "regression", "x": "a", "y": "b", "points": 5, "band": "mean", "level": 0.8}}"#,
        #"{"statistics": {"op": "regression", "x": "a", "y": "b"}}"#,
        #"{"statistics": {"op": "regression", "x": "a", "y": "b", "at": [1]}}"#,
        #"{"statistics": {"op": "loess", "x": "a", "y": "b", "span": 0.5, "iterations": 0, "at": [1]}}"#,
        #"{"statistics": {"op": "loess", "x": "a", "y": "b", "span": 0.5, "points": 9}}"#,
        #"{"statistics": {"op": "histogram", "column": "v", "bins": "scott", "closure": "left-closed-right-open-last-closed"}}"#,
        #"{"statistics": {"op": "histogram", "column": "v", "bins": 12}}"#,
        #"{"statistics": {"op": "roc", "score": "s", "label": "l", "positive": true}}"#,
        #"{"statistics": {"op": "quantile", "column": "v", "against": "normal", "points": 20, "method": "linear-r7"}}"#,
        #"{"statistics": {"op": "quantile", "column": "v", "against": {"group": 3}, "probabilities": [0.1, 0.9], "method": "weibull-r6"}}"#,
        #"{"statistics": {"op": "quantile", "column": "v", "against": {"column": "w"}, "points": 2, "method": "inverse-cdf-r1"}}"#,
        #"{"statistics": {"op": "correlation", "columns": ["a", "b"], "method": "kendall", "missing": "complete-pairs"}}"#,
        #"{"statistics": {"op": "sampling", "column": "v", "method": "bootstrap", "frames": 20, "size": 5, "seed": 1}}"#,
    ]

    @Test func recipesFit() throws {
        let recipes = try JSON.parse(String(contentsOf: Self.root.appending(path: "Examples/recipes.json"), encoding: .utf8)).arrayValue!
        for recipe in recipes {
            #expect(try Self.fitsSchema(recipe["pipeline"]!), "\(recipe["purpose"]!)")
            #expect(try Self.fitsSchema(PivotPipeline(json: recipe["pipeline"]!).json), "\(recipe["purpose"]!)")
        }
    }

    /// Damages a definition in every place. Whatever one of the two still accepts, the other has to accept.
    @Test(arguments: everyForm) func schemaAndParserAgree(step: String) throws {
        let step = try JSON.parse(step)
        func pipeline(_ step: JSON) -> JSON { .object(["version": 1, "steps": [step]]) }
        #expect(try Self.fitsSchema(pipeline(step)))
        #expect(throws: Never.self) { try PivotPipeline(json: pipeline(step)) }
        for damaged in Self.variants(step) {
            #expect(try Self.fitsSchema(pipeline(damaged)) == Self.isRead(pipeline(damaged)), "\(damaged)")
        }
    }

    /// The same value with one member missing, added, or of another kind.
    static func variants(_ json: JSON) -> [JSON] {
        if let object = json.objectValue {
            let members = object.map { ($0.key.string, $0.value) }
            func with(_ members: [(String, JSON)]) -> JSON {
                .object(try! JSONObject(members: members.map { JSONMember($0.0, value: $0.1) }))
            }
            var results = [with(members + [("extra", 1)])]
            for (index, member) in members.enumerated() {
                results.append(with(members.enumerated().filter { $0.offset != index }.map(\.element)))
                for value in variants(member.1) {
                    var changed = members
                    changed[index].1 = value
                    results.append(with(changed))
                }
            }
            return results + [1, "x", []]
        }
        if let items = json.arrayValue {
            return items.indices.flatMap { index in
                // Without the other items, which are damaged in turn.
                variants(items[index]).map { .array([$0]) }
            } + [1, "x", [:], .array(items + [[[]]])]
        }
        return ["", "x", try! .number(parsing: "1.5"), [], [:]].filter { $0 != json }
    }
}
