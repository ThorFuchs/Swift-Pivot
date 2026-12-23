// SPDX-License-Identifier: Apache-2.0
import JSON
import Testing
@testable import Pivot

/// Six orders: the example of the README.
let orders = """
[{"region": "North", "channel": "Direct",  "month": "2026-01", "date": "2026-01-05", "amount": 19.90},
 {"region": "North", "channel": "Direct",  "month": "2026-02", "date": "2026-02-11", "amount": 35.10},
 {"region": "North", "channel": "Partner", "month": "2026-01", "date": "2026-01-20", "amount": 12.00},
 {"region": "South", "channel": "Direct",  "month": "2026-01", "date": "2026-01-31", "amount": 48.50},
 {"region": "South", "channel": "Partner", "month": "2026-02", "date": "2026-02-01", "amount": 0.10},
 {"region": "South", "channel": "Partner", "month": "2026-02", "date": "2026-02-28", "amount": 0.20}]
"""

func source(_ json: String = orders, additive: Bool? = true) throws -> PivotSource {
    try PivotSource(columns: [.init("amount", unit: "EUR", isAdditive: additive)], json: JSON.parse(json))
}

func evaluate(_ definition: String, _ rows: String = orders, additive: Bool? = true) throws -> PivotResult {
    try PivotDefinition(json: JSON.parse(definition)).evaluate(source(rows, additive: additive))
}

/// Every row as `value|value|…`, `-` for no value.
func lines(_ result: PivotResult) -> [String] {
    result.rows.map { row in row.values.map { $0.map { $0.stringValue ?? $0.description } ?? "-" }.joined(separator: "|") }
}

func expectFailure(_ code: PivotError.Code, at path: String? = nil, _ definition: String, _ rows: String = orders,
                   additive: Bool? = true, sourceLocation: SourceLocation = #_sourceLocation) {
    do {
        let result = try evaluate(definition, rows, additive: additive)
        Issue.record("expected \(code), got \(lines(result))", sourceLocation: sourceLocation)
    } catch let error as PivotError {
        #expect(error.code == code, "\(error)", sourceLocation: sourceLocation)
        if let path { #expect(error.path == path, sourceLocation: sourceLocation) }
    } catch {
        Issue.record(error, sourceLocation: sourceLocation)
    }
}
