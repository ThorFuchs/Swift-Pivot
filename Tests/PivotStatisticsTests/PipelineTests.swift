// SPDX-License-Identifier: Apache-2.0
import JSON
import Pivot
import PivotStatistics
import Testing

@Suite struct PipelineTests {
    let source = try! PivotSource(json: JSON.parse("""
        [{"g": "a", "x": 1}, {"g": "a", "x": 2}, {"g": "b", "x": 4}, {"g": "b", "x": 8}, {"g": "c", "x": 9}]
        """))
    let text = """
        {"version": 1, "digits": 4, "steps": [
          {"pivot": {"groupBy": ["g"], "measures": [{"as": "mean", "op": "mean", "column": "x"}], "sort": [{"column": "mean", "order": "descending"}]}},
          {"pivot": {"filter": [{"not": {"column": "g", "op": "in", "values": ["c"]}}], "measures": [{"as": "ratio", "op": "mean", "column": "mean"}, {"as": "n", "op": "count"}],
                     "calculate": [{"as": "third", "op": "divide", "column": "ratio", "with": 3}]}}
        ]}
        """

    @Test func leadsBackToTheSource() throws {
        let pipeline = try PivotPipeline(json: JSON.parse(text))
        let result = try pipeline.evaluate(source)
        #expect(result.table[0, "ratio"] == .number(try JSONNumber(parsing: "3.75")))
        #expect(result.table[0, "third"] == .number(try JSONNumber(parsing: "1.25")))
        #expect(result.table.rows[0].sourceRows == [0, 1, 2, 3])
        #expect(result.steps.map(\.table.rows.count) == [3, 1])
        #expect(try PivotPipeline(json: pipeline.json) == pipeline)
    }

    @Test func limitsTheDigitsOfEveryStep() throws {
        let third = PivotDefinition(select: ["x"], calculate: [.init("y", .arithmetic(.divide, .constant(3)), of: "x")])
        func value(_ digits: Int?) throws -> String {
            try PivotPipeline([.pivot(third)], digits: digits).evaluate(source).table[0, "y"]!.description
        }
        #expect(try value(4) == "0.3333")
        #expect(try value(nil).count == 36)
        #expect(try value(200) == value(nil))
        #expect(throws: PivotError.self) { try value(0) }
    }

    @Test func statisticsSayWhatTheyFitted() throws {
        let pipeline = PivotPipeline([
            .pivot(PivotDefinition(filter: [], select: ["g", "x"])),
            .statistics(StatisticsDefinition(.density(.init(of: "x", bandwidth: .silverman, points: 8)))),
        ])
        guard case .statistics(let density) = try pipeline.evaluate(source).steps[1] else { return #expect(Bool(false)) }
        #expect(density.groups[0, "bandwidth"] != nil)
        #expect(try PivotPipeline(json: pipeline.json) == pipeline)
    }

    @Test(arguments: [
        (#"{"version": 2, "steps": []}"#, "version"),
        (#"{"version": 1}"#, "steps"),
        (#"{"version": 1, "steps": []}"#, "steps"),
        (#"{"version": 1, "steps": [{"pivot": {}, "statistics": {}}]}"#, "steps[0]"),
        (#"{"version": 1, "steps": [{"join": {}}]}"#, "steps[0].join"),
        (#"{"version": 1, "steps": [{"pivot": {"version": 2}}]}"#, "steps[0].pivot.version"),
        (#"{"version": 1, "steps": [{"pivot": {}}, {"pivot": {"limits": 3}}]}"#, "steps[1].pivot.limits"),
    ]) func malformed(_ text: String, _ path: String) throws {
        let error = #expect(throws: PivotError.self) { try PivotPipeline(json: JSON.parse(text)) }
        #expect(error?.path == path)
        #expect(error?.code == .malformedDefinition)
    }

    @Test func errorsNameTheStepAndTheSourceRow() throws {
        let source = try PivotSource(json: JSON.parse(#"[{"g": "a", "x": 1}, {"g": "b", "x": "?"}, {"g": "c", "x": "?"}, {"g": "c", "x": "?"}]"#))
        func error(_ first: PivotDefinition) -> PivotError? {
            let sum = PivotDefinition(measures: [.init("sum", .sum, of: "x")])
            return #expect(throws: PivotError.self) { try PivotPipeline([.pivot(first), .pivot(sum)]).evaluate(source) }
        }
        let first = error(PivotDefinition(select: ["y"]))
        #expect(first?.path.hasPrefix("steps[0].pivot.") == true)
        let one = error(PivotDefinition(filter: [.init("g", .isOneOf(["a", "b"]))], select: ["x"]))
        #expect(one?.path.hasPrefix("steps[1].pivot.measures[0]") == true)
        #expect(one?.row == 1)
        let several = error(PivotDefinition(filter: [.init("g", .isOneOf(["c"]))], groupBy: ["x"]))
        #expect(several?.row == nil)
    }
}
