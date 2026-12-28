// SPDX-License-Identifier: Apache-2.0
import JSON

extension PivotDefinition {
    /// The version of the JSON form that this package reads and writes.
    public static let version = 1

    /// Reads the JSON form. Unknown members and versions are errors, so a
    /// step is never dropped unnoticed.
    public init(json: JSON) throws {
        let root = try Members(json, at: "")
        guard try root.required("version").numberValue == JSONNumber(integer: Self.version) else {
            throw PivotError(.malformedDefinition, at: "version", "Only version \(Self.version) is supported.")
        }
        try self.init(
            unpivot: root.optional("unpivot").map { try Unpivot(json: $0, at: "unpivot") },
            filter: root.list("filter", Condition.init),
            derive: root.list("derive", Derivation.init),
            groupBy: root.names("groupBy"),
            measures: root.list("measures", Measure.init),
            select: root.names("select"),
            complete: root.list("complete", Completion.init),
            pivot: root.optional("pivot").map { try Pivot(json: $0, at: "pivot") },
            calculate: root.list("calculate", Calculation.init),
            having: root.list("having", Condition.init),
            top: root.optional("top").map { try Top(json: $0, at: "top") },
            sort: root.list("sort", SortKey.init),
            limit: root.integer("limit"),
            sequence: root.optional("sequence").map { try LevelSequence(json: $0, at: "sequence") },
            expand: root.optional("expand").map { try Expansion(json: $0, at: "expand") },
            output: root.list("output", Output.init),
            digits: root.integer("digits") ?? Self.defaultDigits
        )
        try root.finish()
    }

    /// The JSON form. Reading it gives an equal definition.
    public var json: JSON {
        var members = [("version", JSON.number(JSONNumber(integer: Self.version)))]
        func add(_ name: String, _ items: [JSON]) {
            if !items.isEmpty { members.append((name, .array(items))) }
        }
        if let unpivot { members.append(("unpivot", unpivot.json)) }
        add("filter", filter.map(\.json))
        add("derive", derive.map(\.json))
        add("groupBy", groupBy.map { .string($0) })
        add("measures", measures.map(\.json))
        add("select", select.map { .string($0) })
        add("complete", complete.map(\.json))
        if let pivot { members.append(("pivot", pivot.json)) }
        add("calculate", calculate.map(\.json))
        add("having", having.map(\.json))
        if let top { members.append(("top", top.json)) }
        add("sort", sort.map(\.json))
        if let limit { members.append(("limit", .number(JSONNumber(integer: limit)))) }
        if let sequence { members.append(("sequence", sequence.json)) }
        if let expand { members.append(("expand", expand.json)) }
        add("output", output.map(\.json))
        if digits != Self.defaultDigits { members.append(("digits", .number(JSONNumber(integer: digits)))) }
        return .members(members)
    }
}

// MARK: Steps

extension PivotDefinition.Unpivot {
    init(json: JSON, at path: String) throws {
        let members = try Members(json, at: path)
        let columns = try members.array("columns").enumerated().map { index, item -> Column in
            if let name = item.stringValue { return Column(name) }
            let column = try Members(item, at: "\(path).columns[\(index)]")
            let read = try Column(column.name("column"), label: column.required("as"))
            try column.finish()
            return read
        }
        try self.init(columns, name: members.name("name"), value: members.name("value"))
        try members.finish()
    }

    var json: JSON {
        .members([("columns", .array(columns.map {
            $0.label == .string($0.column) ? .string($0.column) : .members([("column", .string($0.column)), ("as", $0.label)])
        })), ("name", .string(name)), ("value", .string(value))])
    }
}

extension PivotDefinition.Pivot {
    init(json: JSON, at path: String) throws {
        let members = try Members(json, at: path)
        let headings: [Heading]? = try members.optional("values") == nil ? nil : members.array("values").enumerated().map { index, item in
            if let name = item.stringValue { return Heading(item, as: name) }
            let heading = try Members(item, at: "\(path).values[\(index)]")
            let read = try Heading(heading.required("value"), as: heading.name("as"))
            try heading.finish()
            return read
        }
        try self.init(rows: members.names("rows"), column: members.name("column"), value: members.name("value"), headings: headings)
        try members.finish()
    }

    var json: JSON {
        var members: [(String, JSON)] = [
            ("rows", .array(rows.map { .string($0) })), ("column", .string(column)), ("value", .string(value)),
        ]
        if let headings {
            members.append(("values", .array(headings.map {
                $0.value == .string($0.name) ? $0.value : .members([("value", $0.value), ("as", .string($0.name))])
            })))
        }
        return .members(members)
    }
}

extension PivotDefinition.Condition {
    init(json: JSON, at path: String) throws {
        let members = try Members(json, at: path)
        let given = ["any", "all", "not"].filter { members.object[$0] != nil }
        guard let form = given.first else {
            self = try Self.test(members)
            return
        }
        switch form {
        case "any": self = try .any(members.list("any", Self.init))
        case "all": self = try .all(members.list("all", Self.init))
        default: self = try .not(Self(json: members.required("not"), at: "\(path).not"))
        }
        try members.finish()
    }

    private static func test(_ members: Members) throws -> Self {
        let op = try members.name("op")
        func value() throws -> JSON { try members.required("value") }
        let test: Test
        switch op {
        case "equals": test = try .isEqual(value())
        case "not-equals": test = try .isNotEqual(value())
        case "less": test = try .isLess(value())
        case "at-most": test = try .isAtMost(value())
        case "greater": test = try .isGreater(value())
        case "at-least": test = try .isAtLeast(value())
        case "in": test = try .isOneOf(members.array("values"))
        case "contains":
            guard let text = try value().stringValue else { throw members.malformed("value", "Expected a text.") }
            test = try .contains(text, ignoresCase: members.flag("ignoreCase"))
        case "present": test = .isPresent
        case "missing": test = .isMissing
        default: throw members.unknown(op, for: "op")
        }
        let condition = try Self(members.name("column"), test)
        try members.finish()
        return condition
    }

    var json: JSON {
        let column: String, test: Test
        switch self {
        case .any(let list): return .members([("any", .array(list.map(\.json)))])
        case .all(let list): return .members([("all", .array(list.map(\.json)))])
        case .not(let inner): return .members([("not", inner.json)])
        case .column(let name, let condition): (column, test) = (name, condition)
        }
        let (op, operand): (String, (String, JSON)?) = switch test {
        case .isEqual(let value): ("equals", ("value", value))
        case .isNotEqual(let value): ("not-equals", ("value", value))
        case .isLess(let value): ("less", ("value", value))
        case .isAtMost(let value): ("at-most", ("value", value))
        case .isGreater(let value): ("greater", ("value", value))
        case .isAtLeast(let value): ("at-least", ("value", value))
        case .isOneOf(let values): ("in", ("values", .array(values)))
        case .contains(let text, _): ("contains", ("value", .string(text)))
        case .isPresent: ("present", nil)
        case .isMissing: ("missing", nil)
        }
        var members: [(String, JSON)] = [("column", .string(column)), ("op", .string(op))]
        if let operand { members.append(operand) }
        if case .contains(_, ignoresCase: true) = test { members.append(("ignoreCase", true)) }
        return .members(members)
    }
}

extension PivotDefinition.Derivation {
    init(json: JSON, at path: String) throws {
        let members = try Members(json, at: path)
        let op = try members.name("op")
        let operation: Operation
        switch op {
        case "bin":
            let division: PivotDefinition.Bins.Division
            if members.optional("edges") != nil {
                division = try .edges(members.array("edges").enumerated().map { index, edge in
                    guard let number = edge.numberValue else {
                        throw PivotError(.malformedDefinition, at: "\(path).edges[\(index)]", "An edge has to be a number.")
                    }
                    return number
                })
            } else {
                division = try .width(members.number("width"), origin: members.optional("origin") == nil
                    ? JSONNumber(integer: 0) : members.number("origin"))
            }
            operation = try .bin(.init(
                division, closure: members.choice("closure") ?? .leftClosed, outside: members.choice("outside") ?? .reject,
                lowerName: members.optionalName("lower"), upperName: members.optionalName("upper")))
        case "date-part":
            guard let part: PivotDefinition.DatePart = try members.choice("part") else {
                throw PivotError(.malformedDefinition, at: "\(path).part", "The part is missing.")
            }
            operation = .datePart(part)
        case _ where PivotDefinition.Arithmetic(rawValue: op) != nil:
            operation = try .arithmetic(PivotDefinition.Arithmetic(rawValue: op)!, .init(members))
        case "absolute": operation = .absolute
        case "round": operation = try .round(to: members.number("to"), members.choice("rounding") ?? .nearest)
        case "days-since":
            if let date = try members.required("with").objectValue {
                let since = try Members(.object(date), at: "\(path).with")
                operation = try .daysSince(.date(since.name("date")))
                try since.finish()
            } else {
                operation = try .daysSince(.column(members.name("with")))
            }
        case "recode":
            _ = try members.required("values")
            let recodings = try members.list("values") { json, path -> Recoding in
                let recoding = try Members(json, at: path)
                let read = try Recoding(recoding.array("from"), as: recoding.required("as"))
                try recoding.finish()
                return read
            }
            operation = try .recode(recodings, unlisted: Unlisted(members))
        case "join":
            guard let separator = try members.required("separator").stringValue else {
                throw members.malformed("separator", "Expected a text.")
            }
            operation = try .join(with: members.names("with"), separator: separator)
        case "number": operation = .number
        default: throw members.unknown(op, for: "op")
        }
        try self.init(members.name("as"), from: members.name("column"), operation)
        try members.finish()
    }

    var json: JSON {
        var members: [(String, JSON)] = [("as", .string(name))]
        switch operation {
        case .bin(let bins):
            members += [("op", .string("bin")), ("column", .string(column))]
            switch bins.division {
            case .edges(let edges): members.append(("edges", .array(edges.map { .number($0) })))
            case .width(let width, let origin):
                members.append(("width", .number(width)))
                if !origin.isZero { members.append(("origin", .number(origin))) }
            }
            members.append(("closure", .string(bins.closure.rawValue)))
            if bins.outside != .reject { members.append(("outside", .string(bins.outside.rawValue))) }
            if let name = bins.lowerName { members.append(("lower", .string(name))) }
            if let name = bins.upperName { members.append(("upper", .string(name))) }
        case .datePart(let part):
            members += [("op", .string("date-part")), ("column", .string(column)), ("part", .string(part.rawValue))]
        case .arithmetic(let arithmetic, let operand):
            members += [("op", .string(arithmetic.rawValue)), ("column", .string(column)), ("with", operand.json)]
        case .absolute: members += [("op", "absolute"), ("column", .string(column))]
        case .round(let step, let rounding):
            members += [("op", "round"), ("column", .string(column)), ("to", .number(step)), ("rounding", .string(rounding.rawValue))]
        case .daysSince(let since):
            let with: JSON = switch since {
            case .column(let name): .string(name)
            case .date(let date): .members([("date", .string(date))])
            }
            members += [("op", "days-since"), ("column", .string(column)), ("with", with)]
        case .recode(let recodings, let unlisted):
            members += [("op", "recode"), ("column", .string(column)), ("values", .array(recodings.map {
                .members([("from", .array($0.values)), ("as", $0.result)])
            }))]
            switch unlisted {
            case .reject: break
            case .keep: members.append(("unlisted", "keep"))
            case .value(let value): members.append(("unlisted", .members([("as", value)])))
            }
        case .join(let others, let separator):
            members += [("op", "join"), ("column", .string(column))]
            if !others.isEmpty { members.append(("with", .array(others.map { .string($0) }))) }
            members.append(("separator", .string(separator)))
        case .number: members += [("op", "number"), ("column", .string(column))]
        }
        return .members(members)
    }
}

extension PivotDefinition.Derivation.Unlisted {
    /// `"reject"`, `"keep"` or `{"as": value}`.
    fileprivate init(_ members: Members) throws {
        guard let json = members.optional("unlisted") else {
            self = .reject
            return
        }
        if json.objectValue != nil {
            let value = try Members(json, at: members.child("unlisted"))
            self = try .value(value.required("as"))
            try value.finish()
            return
        }
        switch json.stringValue {
        case "reject": self = .reject
        case "keep": self = .keep
        default: throw members.malformed("unlisted", "Expected reject, keep or an object with as.")
        }
    }
}

extension PivotDefinition.Operand {
    /// The member `with`: the name of a column or a number.
    fileprivate init(_ members: Members) throws {
        if let number = try members.required("with").numberValue {
            self = .constant(number)
        } else {
            self = try .column(members.name("with"))
        }
    }

    fileprivate var json: JSON {
        switch self {
        case .column(let name): .string(name)
        case .constant(let number): .number(number)
        }
    }
}

extension PivotDefinition.Measure {
    init(json: JSON, at path: String) throws {
        let members = try Members(json, at: path)
        let op = try members.name("op")
        let operation: Operation
        switch op {
        case "count": operation = .count
        case "count-distinct": operation = .countDistinct
        case "sum": operation = .sum
        case "mean": operation = .mean
        case "min": operation = .min
        case "max": operation = .max
        case "first": operation = try .first(by: members.requiredOrder())
        case "last": operation = try .last(by: members.requiredOrder())
        case "list": operation = .list
        case "median": operation = .median
        case "quantile": operation = try .quantile(probability: members.number("probability"), members.requiredChoice("method"))
        case "variance": operation = try .variance(members.requiredChoice("of"))
        case "standard-deviation": operation = try .standardDeviation(members.requiredChoice("of"))
        case "lower-whisker": operation = try .lowerWhisker(reach: members.number("reach"), members.requiredChoice("method"))
        case "upper-whisker": operation = try .upperWhisker(reach: members.number("reach"), members.requiredChoice("method"))
        default: throw members.unknown(op, for: "op")
        }
        let column = try operation == .count ? members.optionalName("column") : members.name("column")
        try self.init(members.name("as"), operation, of: column, weight: members.optionalName("weight"),
                      filter: members.list("filter", PivotDefinition.Condition.init),
                      empty: members.optional("empty") == nil ? nil : members.number("empty"))
        try members.finish()
    }

    var json: JSON {
        var members: [(String, JSON)] = [
            ("as", .string(name)), ("op", .string(operation.name)),
        ]
        if let column { members.append(("column", .string(column))) }
        switch operation {
        case .quantile(let probability, let method):
            members += [("probability", .number(probability)), ("method", .string(method.rawValue))]
        case .variance(let spread), .standardDeviation(let spread): members.append(("of", .string(spread.rawValue)))
        case .lowerWhisker(let reach, let method), .upperWhisker(let reach, let method):
            members += [("reach", .number(reach)), ("method", .string(method.rawValue))]
        case .first(let order), .last(let order): members.append(("order", .array(order.map(\.json))))
        case .count, .countDistinct, .sum, .mean, .min, .max, .list, .median: break
        }
        if let weight { members.append(("weight", .string(weight))) }
        if !filter.isEmpty { members.append(("filter", .array(filter.map(\.json)))) }
        if let empty { members.append(("empty", .number(empty))) }
        return .members(members)
    }
}

extension PivotDefinition.Completion {
    init(json: JSON, at path: String) throws {
        if let column = json.stringValue {
            self.init(column)
            return
        }
        let members = try Members(json, at: path)
        try self.init(members.name("column"), values: members.array("values"))
        try members.finish()
    }

    var json: JSON {
        guard let values else { return .string(column) }
        return .members([("column", .string(column)), ("values", .array(values))])
    }
}

extension PivotDefinition.Calculation {
    init(json: JSON, at path: String) throws {
        let members = try Members(json, at: path)
        let op = try members.name("op")
        let operation: Operation
        switch op {
        case "share": operation = .share
        case "cumulative": operation = try .cumulative(members.choice("function") ?? .sum)
        case "rank": operation = try .rank(from: members.choice("from") ?? .largest, ties: members.choice("ties") ?? .skip)
        case "difference":
            operation = try .difference(to: members.optional("to").map { try Reference(json: $0, at: "\(path).to") } ?? .previous())
        case "ratio": operation = try .ratio(to: Reference(json: members.required("to"), at: "\(path).to"))
        case "window":
            operation = try .window(.init(
                members.requiredChoice("function"), preceding: members.integer("preceding") ?? 0,
                following: members.integer("following") ?? 0, allowsPartial: members.flag("partial")))
        case "normalize": operation = try .normalize(Normalization(members, at: path))
        case "allocate":
            if let units = try members.integer("units") {
                operation = .allocate(.units(units))
            } else {
                operation = try .allocate(.unitSize(members.number("unitSize"), members.requiredChoice("rounding")))
            }
        case _ where PivotDefinition.Arithmetic(rawValue: op) != nil:
            operation = try .arithmetic(PivotDefinition.Arithmetic(rawValue: op)!, .init(members))
        case "absolute": operation = .absolute
        case "round": operation = try .round(to: members.number("to"), members.choice("rounding") ?? .nearest)
        case "fill":
            let method = try members.name("method")
            switch method {
            case "previous": operation = .fill(.previous)
            case "next": operation = .fill(.next)
            case "linear": operation = .fill(.linear)
            case "value": operation = try .fill(.value(members.number("value")))
            default: throw members.unknown(method, for: "method")
            }
        case "smooth": operation = try .smooth(factor: members.number("factor"))
        default: throw members.unknown(op, for: "op")
        }
        try self.init(members.name("as"), operation, of: members.name("column"), within: members.names("within"),
                      order: members.list("order", PivotDefinition.SortKey.init))
        try members.finish()
    }

    var json: JSON {
        var members: [(String, JSON)] = [
            ("as", .string(name)), ("op", .string(operation.name)), ("column", .string(column)),
        ]
        switch operation {
        case .share, .absolute, .cumulative(.sum), .difference(.previous(1)): break
        case .cumulative(let function): members.append(("function", .string(function.rawValue)))
        case .rank(let end, let ties):
            if end != .largest { members.append(("from", .string(end.rawValue))) }
            if ties != .skip { members.append(("ties", .string(ties.rawValue))) }
        case .arithmetic(_, let operand): members.append(("with", operand.json))
        case .round(let step, let rounding): members += [("to", .number(step)), ("rounding", .string(rounding.rawValue))]
        case .fill(.previous): members.append(("method", "previous"))
        case .fill(.next): members.append(("method", "next"))
        case .fill(.linear): members.append(("method", "linear"))
        case .fill(.value(let value)): members += [("method", "value"), ("value", .number(value))]
        case .smooth(let factor): members.append(("factor", .number(factor)))
        case .difference(let reference), .ratio(let reference): members.append(("to", reference.json))
        case .window(let window):
            members.append(("function", .string(window.function.rawValue)))
            if window.preceding != 0 { members.append(("preceding", .number(JSONNumber(integer: window.preceding)))) }
            if window.following != 0 { members.append(("following", .number(JSONNumber(integer: window.following)))) }
            if window.allowsPartial { members.append(("partial", true)) }
        case .normalize(let normalization): members += normalization.members
        case .allocate(.units(let units)): members.append(("units", .number(JSONNumber(integer: units))))
        case .allocate(.unitSize(let size, let rounding)):
            members += [("unitSize", .number(size)), ("rounding", .string(rounding.rawValue))]
        }
        if !within.isEmpty { members.append(("within", .array(within.map { .string($0) }))) }
        if !order.isEmpty { members.append(("order", .array(order.map(\.json)))) }
        return .members(members)
    }
}

extension PivotDefinition.Calculation.Reference {
    /// `"previous"`, `"first"`, `{"previous": 12}`, `{"row": condition}` or `{"column": name}`.
    init(json: JSON, at path: String) throws {
        if let word = json.stringValue {
            switch word {
            case "previous": self = .previous()
            case "first": self = .first
            default:
                throw PivotError(.malformedDefinition, at: path, "Unknown value \(word). Possible: previous, first or an object.")
            }
            return
        }
        let members = try Members(json, at: path)
        if let count = try members.integer("previous") {
            self = .previous(count)
        } else if let row = members.optional("row") {
            self = try .row(.init(json: row, at: "\(path).row"))
        } else {
            self = try .column(members.name("column"))
        }
        try members.finish()
    }

    var json: JSON {
        switch self {
        case .previous(1): "previous"
        case .previous(let count): .members([("previous", .number(JSONNumber(integer: count)))])
        case .first: "first"
        case .row(let condition): .members([("row", condition.json)])
        case .column(let name): .members([("column", .string(name))])
        }
    }
}

extension PivotDefinition.Calculation.Normalization {
    fileprivate init(_ members: Members, at path: String) throws {
        let method = try members.name("method")
        switch method {
        case "min-max": self = .minMax
        case "largest": self = .largest
        case "z-score": self = try .zScore(members.requiredChoice("of"))
        case "domains":
            _ = try members.required("domains")
            self = try .domains(members.list("domains") { json, path in
                let domain = try Members(json, at: path)
                let read = try PivotDefinition.Calculation.Domain(
                    for: domain.optional("for") == nil ? [] : domain.array("for"), zero: domain.number("zero"), one: domain.number("one"))
                try domain.finish()
                return read
            })
        default: throw members.unknown(method, for: "method")
        }
    }

    fileprivate var members: [(String, JSON)] {
        switch self {
        case .minMax: [("method", "min-max")]
        case .largest: [("method", "largest")]
        case .zScore(let spread): [("method", "z-score"), ("of", .string(spread.rawValue))]
        case .domains(let domains):
            [("method", "domains"), ("domains", .array(domains.map { domain in
                .members((domain.partition.isEmpty ? [] : [("for", .array(domain.partition))])
                    + [("zero", .number(domain.zero)), ("one", .number(domain.one))])
            }))]
        }
    }
}

extension PivotDefinition.LevelSequence {
    init(json: JSON, at path: String) throws {
        let members = try Members(json, at: path)
        guard let reversal = try members.integer("reversal") else {
            throw PivotError(.malformedDefinition, at: "\(path).reversal", "The member is missing.")
        }
        try self.init(
            of: members.name("column"), within: members.names("within"), order: members.list("order", PivotDefinition.SortKey.init),
            step: members.number("step"), reversal: reversal, start: members.optional("start") == nil ? nil : members.number("start"),
            index: members.optionalName("index") ?? "index", open: members.optionalName("open") ?? "open",
            close: members.optionalName("close") ?? "close")
        try members.finish()
    }

    var json: JSON {
        var members: [(String, JSON)] = [("column", .string(column))]
        if !within.isEmpty { members.append(("within", .array(within.map { .string($0) }))) }
        members += [("order", .array(order.map(\.json))), ("step", .number(step)), ("reversal", .number(JSONNumber(integer: reversal)))]
        if let start { members.append(("start", .number(start))) }
        return .members(members + [("index", .string(index)), ("open", .string(open)), ("close", .string(close))])
    }
}

extension PivotDefinition.Expansion {
    init(json: JSON, at path: String) throws {
        let members = try Members(json, at: path)
        let grid = try members.optional("grid").map { json -> Grid in
            let grid = try Members(json, at: "\(path).grid")
            guard let columns = try grid.integer("columns") else {
                throw PivotError(.malformedDefinition, at: "\(path).grid.columns", "The member is missing.")
            }
            let read = try Grid(columns: columns, row: grid.optionalName("row") ?? "row", column: grid.optionalName("column") ?? "column")
            try grid.finish()
            return read
        }
        try self.init(by: members.name("by"), position: members.optionalName("position") ?? "position",
                      within: members.optional("within") == nil ? nil : members.names("within"), grid: grid)
        try members.finish()
    }

    var json: JSON {
        var members: [(String, JSON)] = [("by", .string(column)), ("position", .string(position))]
        if let within { members.append(("within", .array(within.map { .string($0) }))) }
        if let grid {
            members.append(("grid", .members([("columns", .number(JSONNumber(integer: grid.columns))), ("row", .string(grid.row)),
                                              ("column", .string(grid.column))])))
        }
        return .members(members)
    }
}

extension PivotDefinition.Output {
    package init(json: JSON, at path: String) throws {
        if let column = json.stringValue {
            self.init(column)
            return
        }
        let members = try Members(json, at: path)
        try self.init(members.name("column"), as: members.name("as"))
        try members.finish()
    }

    package var json: JSON { name == column ? .string(column) : .members([("column", .string(column)), ("as", .string(name))]) }
}

extension PivotDefinition.Top {
    init(json: JSON, at path: String) throws {
        let members = try Members(json, at: path)
        guard let count = try members.integer("count") else {
            throw PivotError(.malformedDefinition, at: "\(path).count", "The count is missing.")
        }
        try self.init(count, of: members.name("column"), by: members.name("by"), others: members.optionalName("others"))
        try members.finish()
    }

    var json: JSON {
        var members: [(String, JSON)] = [
            ("column", .string(column)), ("count", .number(JSONNumber(integer: count))), ("by", .string(measure)),
        ]
        if let others { members.append(("others", .string(others))) }
        return .members(members)
    }
}

extension Members {
    fileprivate func requiredOrder() throws -> [PivotDefinition.SortKey] {
        _ = try required("order")
        return try list("order", PivotDefinition.SortKey.init)
    }
}

extension PivotDefinition.SortKey {
    init(json: JSON, at path: String) throws {
        if let column = json.stringValue {
            self.init(column)
            return
        }
        let members = try Members(json, at: path)
        let order = try members.optionalName("order") ?? "ascending"
        guard ["ascending", "descending"].contains(order) else { throw members.unknown(order, for: "order") }
        try self.init(members.name("column"), descending: order == "descending")
        try members.finish()
    }

    var json: JSON {
        isDescending ? .members([("column", .string(column)), ("order", "descending")]) : .string(column)
    }
}
