// SPDX-License-Identifier: Apache-2.0
import Foundation
import JSON
import Pivot
import PivotStatistics
import Testing

/// Every recipe in Examples/recipes.json has to run. Its results are written
/// to the folder in the variable `RECIPE_OUTPUT`, if there is one, to check
/// them against the contracts of Swift-Diagram-Catalog.
@Test func recipesRun() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let recipes = try JSON.parse(String(contentsOf: root.appending(path: "Examples/recipes.json"), encoding: .utf8)).arrayValue!
    var results: [JSON] = []
    for recipe in recipes {
        let type = recipe["type"]!.stringValue!
        var source = try PivotSource(json: recipe["rows"]!)
        for step in recipe["steps"]!.arrayValue! {
            let result = if let definition = step["pivot"] {
                try PivotDefinition(json: definition).evaluate(source)
            } else {
                try StatisticsDefinition(json: step["statistics"]!).evaluate(source).table
            }
            source = try PivotSource(result)
        }
        #expect(!source.rows.isEmpty, "\(type)")
        results.append(.object(["type": .string(type), "data": .array(source.rows.map { .object($0) })]))
    }
    if let folder = ProcessInfo.processInfo.environment["RECIPE_OUTPUT"] {
        try JSON.array(results).description.write(to: URL(filePath: folder).appending(path: "results.json"), atomically: true, encoding: .utf8)
    }
}
