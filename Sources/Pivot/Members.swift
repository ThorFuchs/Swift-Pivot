// SPDX-License-Identifier: Apache-2.0
import JSON

extension JSON {
    /// An object from distinct names written in this file.
    package static func members(_ members: [(String, JSON)]) -> JSON {
        guard let object = try? JSONObject(members: members.map { JSONMember($0.0, value: $0.1) }) else {
            preconditionFailure("the member names are distinct")
        }
        return .object(object)
    }
}

/// The members of one object, with the names read so far.
package final class Members {
    package let object: JSONObject
    package let path: String
    private var known: Set<String> = []

    package init(_ json: JSON, at path: String) throws {
        guard let object = json.objectValue else {
            throw PivotError(.malformedDefinition, at: path.isEmpty ? "definition" : path, "Expected an object.")
        }
        self.object = object
        self.path = path
    }

    package func child(_ name: String) -> String { path.isEmpty ? name : "\(path).\(name)" }

    package func optional(_ name: String) -> JSON? {
        known.insert(name)
        return object[name]
    }

    package func required(_ name: String) throws -> JSON {
        guard let value = optional(name) else { throw malformed(name, "The member is missing.") }
        return value
    }

    package func optionalName(_ name: String) throws -> String? {
        guard let value = optional(name) else { return nil }
        guard let text = value.stringValue, !text.isEmpty else { throw malformed(name, "Expected a text that isn't empty.") }
        return text
    }

    package func name(_ name: String) throws -> String {
        _ = try required(name)
        return try optionalName(name)!
    }

    package func number(_ name: String) throws -> JSONNumber {
        guard let number = try required(name).numberValue else { throw malformed(name, "Expected a number.") }
        return number
    }

    package func integer(_ name: String) throws -> Int? {
        guard let value = optional(name) else { return nil }
        guard let integer = value.intValue else { throw malformed(name, "Expected an integer.") }
        return integer
    }

    package func array(_ name: String) throws -> [JSON] {
        guard let items = try required(name).arrayValue else { throw malformed(name, "Expected an array.") }
        return items
    }

    package func names(_ name: String) throws -> [String] {
        guard optional(name) != nil else { return [] }
        return try array(name).enumerated().map { index, item in
            guard let text = item.stringValue else { throw malformed("\(name)[\(index)]", "Expected a column name.") }
            return text
        }
    }

    package func list<Item>(_ name: String, _ read: (JSON, String) throws -> Item) throws -> [Item] {
        guard optional(name) != nil else { return [] }
        return try array(name).enumerated().map { try read($1, "\(child(name))[\($0)]") }
    }

    package func choice<Choice: RawRepresentable & CaseIterable>(_ name: String) throws -> Choice? where Choice.RawValue == String {
        guard let text = try optionalName(name) else { return nil }
        guard let choice = Choice(rawValue: text) else {
            let options = Choice.allCases.map(\.rawValue).joined(separator: ", ")
            throw malformed(name, "Unknown value \(text). Possible: \(options).")
        }
        return choice
    }

    package func requiredChoice<Choice: RawRepresentable & CaseIterable>(_ name: String) throws -> Choice where Choice.RawValue == String {
        _ = try required(name)
        return try choice(name)!
    }

    package func flag(_ name: String) throws -> Bool {
        guard let value = optional(name) else { return false }
        guard let flag = value.booleanValue else { throw malformed(name, "Expected true or false.") }
        return flag
    }

    package func unknown(_ value: String, for name: String) -> PivotError { malformed(name, "Unknown value \(value).") }

    package func malformed(_ name: String, _ message: String) -> PivotError {
        PivotError(.malformedDefinition, at: child(name), message)
    }

    package func finish() throws {
        if let extra = object.first(where: { !known.contains($0.key.string) }) {
            throw malformed(extra.key.string, "Unknown member.")
        }
    }
}
