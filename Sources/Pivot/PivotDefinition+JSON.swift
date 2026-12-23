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
            filter: root.list("filter", Condition.init),
            derive: root.list("derive", Derivation.init),
            groupBy: root.names("groupBy"),
            measures: root.list("measures", Measure.init),
            select: root.names("select"),
            complete: root.list("complete", Completion.init),
            calculate: root.list("calculate", Calculation.init),
            having: root.list("having", Condition.init),
            top: root.optional("top").map { try Top(json: $0, at: "top") },
            sort: root.list("sort", SortKey.init),
            limit: root.integer("limit"),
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
        add("filter", filter.map(\.json))
        add("derive", derive.map(\.json))
        add("groupBy", groupBy.map { .string($0) })
        add("measures", measures.map(\.json))
        add("select", select.map { .string($0) })
        add("complete", complete.map(\.json))
        add("calculate", calculate.map(\.json))
        add("having", having.map(\.json))
        if let top { members.append(("top", top.json)) }
        add("sort", sort.map(\.json))
        if let limit { members.append(("limit", .number(JSONNumber(integer: limit)))) }
        if digits != Self.defaultDigits { members.append(("digits", .number(JSONNumber(integer: digits)))) }
        return .members(members)
    }
}

// MARK: Steps

extension PivotDefinition.Condition {
    init(json: JSON, at path: String) throws {
        let members = try Members(json, at: path)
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
        case "present": test = .isPresent
        case "missing": test = .isMissing
        default: throw members.unknown(op, for: "op")
        }
        try self.init(members.name("column"), test)
        try members.finish()
    }

    var json: JSON {
        let (op, operand): (String, (String, JSON)?) = switch test {
        case .isEqual(let value): ("equals", ("value", value))
        case .isNotEqual(let value): ("not-equals", ("value", value))
        case .isLess(let value): ("less", ("value", value))
        case .isAtMost(let value): ("at-most", ("value", value))
        case .isGreater(let value): ("greater", ("value", value))
        case .isAtLeast(let value): ("at-least", ("value", value))
        case .isOneOf(let values): ("in", ("values", .array(values)))
        case .isPresent: ("present", nil)
        case .isMissing: ("missing", nil)
        }
        return .members([("column", .string(column)), ("op", .string(op))] + (operand.map { [$0] } ?? []))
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
            if let edges = members.optional("edges") {
                division = try .edges((edges.arrayValue ?? []).enumerated().map { index, edge in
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
        }
        return .members(members)
    }
}

extension PivotDefinition.Measure {
    init(json: JSON, at path: String) throws {
        let members = try Members(json, at: path)
        let op = try members.name("op")
        guard let operation = Operation(rawValue: op) else { throw members.unknown(op, for: "op") }
        try self.init(members.name("as"), operation, of: members.optionalName("column"),
                      empty: members.optional("empty") == nil ? nil : members.number("empty"))
        try members.finish()
    }

    var json: JSON {
        var members: [(String, JSON)] = [
            ("as", .string(name)), ("op", .string(operation.rawValue)),
        ]
        if let column { members.append(("column", .string(column))) }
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
        guard let operation = Operation(rawValue: op) else { throw members.unknown(op, for: "op") }
        try self.init(members.name("as"), operation, of: members.name("column"), within: members.names("within"),
                      order: members.list("order", PivotDefinition.SortKey.init))
        try members.finish()
    }

    var json: JSON {
        var members: [(String, JSON)] = [
            ("as", .string(name)), ("op", .string(operation.rawValue)), ("column", .string(column)),
        ]
        if !within.isEmpty { members.append(("within", .array(within.map { .string($0) }))) }
        if !order.isEmpty { members.append(("order", .array(order.map(\.json)))) }
        return .members(members)
    }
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

// MARK: Reading

extension JSON {
    /// An object from distinct names written in this file.
    fileprivate static func members(_ members: [(String, JSON)]) -> JSON {
        guard let object = try? JSONObject(members: members.map { JSONMember($0.0, value: $0.1) }) else {
            preconditionFailure("the member names are distinct")
        }
        return .object(object)
    }
}

/// The members of one object, with the names read so far.
private final class Members {
    let object: JSONObject
    let path: String
    private var known: Set<String> = []

    init(_ json: JSON, at path: String) throws {
        guard let object = json.objectValue else {
            throw PivotError(.malformedDefinition, at: path.isEmpty ? "definition" : path, "Expected an object.")
        }
        self.object = object
        self.path = path
    }

    func child(_ name: String) -> String { path.isEmpty ? name : "\(path).\(name)" }

    func optional(_ name: String) -> JSON? {
        known.insert(name)
        return object[name]
    }

    func required(_ name: String) throws -> JSON {
        guard let value = optional(name) else { throw malformed(name, "The member is missing.") }
        return value
    }

    func optionalName(_ name: String) throws -> String? {
        guard let value = optional(name) else { return nil }
        guard let text = value.stringValue, !text.isEmpty else { throw malformed(name, "Expected a text that isn't empty.") }
        return text
    }

    func name(_ name: String) throws -> String {
        _ = try required(name)
        return try optionalName(name)!
    }

    func number(_ name: String) throws -> JSONNumber {
        guard let number = try required(name).numberValue else { throw malformed(name, "Expected a number.") }
        return number
    }

    func integer(_ name: String) throws -> Int? {
        guard let value = optional(name) else { return nil }
        guard let integer = value.intValue else { throw malformed(name, "Expected an integer.") }
        return integer
    }

    func array(_ name: String) throws -> [JSON] {
        guard let items = try required(name).arrayValue else { throw malformed(name, "Expected an array.") }
        return items
    }

    func names(_ name: String) throws -> [String] {
        guard optional(name) != nil else { return [] }
        return try array(name).enumerated().map { index, item in
            guard let text = item.stringValue else { throw malformed("\(name)[\(index)]", "Expected a column name.") }
            return text
        }
    }

    func list<Item>(_ name: String, _ read: (JSON, String) throws -> Item) throws -> [Item] {
        guard optional(name) != nil else { return [] }
        return try array(name).enumerated().map { try read($1, "\(child(name))[\($0)]") }
    }

    func choice<Choice: RawRepresentable & CaseIterable>(_ name: String) throws -> Choice? where Choice.RawValue == String {
        guard let text = try optionalName(name) else { return nil }
        guard let choice = Choice(rawValue: text) else {
            let options = Choice.allCases.map(\.rawValue).joined(separator: ", ")
            throw malformed(name, "Unknown value \(text). Possible: \(options).")
        }
        return choice
    }

    func unknown(_ value: String, for name: String) -> PivotError { malformed(name, "Unknown value \(value).") }

    func malformed(_ name: String, _ message: String) -> PivotError {
        PivotError(.malformedDefinition, at: child(name), message)
    }

    func finish() throws {
        if let extra = object.first(where: { !known.contains($0.key.string) }) {
            throw malformed(extra.key.string, "Unknown member.")
        }
    }
}
