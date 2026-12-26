import JSON
import Pivot

let rows = try JSON.parse("""
    [{"region": "North", "channel": "Direct",  "amount": 19.90},
     {"region": "North", "channel": "Direct",  "amount": 35.10},
     {"region": "North", "channel": "Partner", "amount": 12.00},
     {"region": "South", "channel": "Direct",  "amount": 48.50},
     {"region": "South", "channel": "Partner", "amount": 0.10},
     {"region": "South", "channel": "Partner", "amount": 0.20}]
    """)
let definition = PivotDefinition(
    groupBy: ["region", "channel"],
    measures: [.init("total", .sum, of: "amount")])

let source = try PivotSource(columns: [.init("amount", unit: "EUR", isAdditive: true)], json: rows)
let result = try definition.evaluate(source)

for (row, object) in zip(result.rows, try result.objects()) {
    print(JSON.object(object), "from rows", row.sourceRows)
}
