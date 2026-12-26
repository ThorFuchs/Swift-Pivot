// SPDX-License-Identifier: Apache-2.0
import Foundation
import JSON
import Pivot
import PivotStatistics
import Testing

/// Every definition in the README and the articles can be read.
@Test func documentedDefinitionsCanBeRead() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    var pages = [root.appending(path: "README.md")]
    for module in ["Pivot", "PivotStatistics", "PivotSQLite"] {
        pages += try FileManager.default.contentsOfDirectory(at: root.appending(path: "Sources/\(module)/\(module).docc"), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "md" }
    }
    var count = 0
    for page in pages {
        let blocks = try String(contentsOf: page, encoding: .utf8).components(separatedBy: "```json\n").dropFirst()
        for block in blocks {
            let json = try JSON.parse(block.components(separatedBy: "```")[0])
            guard let object = json.objectValue else { continue }
            count += 1
            #expect(throws: Never.self, "\(page.lastPathComponent)") {
                if object.contains(where: { $0.key.string == "steps" }) {
                    _ = try PivotPipeline(json: json)
                } else if object.contains(where: { $0.key.string == "op" }) {
                    _ = try StatisticsDefinition(json: json)
                } else {
                    _ = try PivotDefinition(json: json)
                }
            }
        }
    }
    #expect(count >= 8)
}
