// SPDX-License-Identifier: Apache-2.0
import Foundation
import JSON
import Pivot
import PivotStatistics
import Testing

/// Every recipe in Examples/recipes.json has to run. Its results are written
/// to the folder in the variable `RECIPE_OUTPUT`, if there is one.
/// Scripts/check-recipes.py holds them against the contracts of Swift-Diagram-Catalog.
@Test func recipesRun() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let recipes = try JSON.parse(String(contentsOf: root.appending(path: "Examples/recipes.json"), encoding: .utf8)).arrayValue!
    var results: [JSON] = []
    for recipe in recipes {
        let type = recipe["type"]!.stringValue!
        do {
            let pipeline = try PivotPipeline(json: recipe["pipeline"]!)
            #expect(try PivotPipeline(json: pipeline.json) == pipeline)
            let rows = try pipeline.evaluate(PivotSource(json: recipe["rows"]!)).table.objects()
            #expect(!rows.isEmpty, "\(type)")
            results.append(.object(["type": .string(type), "data": .array(rows.map { .object($0) })]))
        } catch {
            Issue.record(error, "\(type)")
        }
    }
    if let folder = ProcessInfo.processInfo.environment["RECIPE_OUTPUT"] {
        try JSON.array(results).description.write(to: URL(filePath: folder).appending(path: "results.json"), atomically: true, encoding: .utf8)
    }
}
