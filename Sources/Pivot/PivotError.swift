// SPDX-License-Identifier: Apache-2.0

/// Why a definition can't be read or evaluated. Nothing is skipped or guessed
/// silently: an evaluation returns a complete result or throws this.
public struct PivotError: Error, Hashable, Sendable, CustomStringConvertible {
    public enum Code: String, Hashable, Sendable, CaseIterable {
        /// The definition's JSON has the wrong shape.
        case malformedDefinition
        /// Steps of the definition contradict each other.
        case contradiction
        /// A step names a column that doesn't exist at that point.
        case unknownColumn
        /// Two columns would have the same name.
        case duplicateColumn
        /// A value has a type the step can't use, such as text in a sum.
        case wrongType
        /// A text isn't a calendar date.
        case invalidDate
        /// A value lies outside the declared bins or domain.
        case outsideDomain
        /// There are too few values, or none that differ, for the method.
        case tooFewValues
        /// The step adds values that are declared not to add up.
        case notAdditive
        /// The input or result is larger than the limits allow.
        case limitExceeded
    }

    public var code: Code
    /// Where in the definition, such as `measures[0].column`.
    public var path: String
    /// The source row the value came from, counted from 0.
    public var row: Int?
    public var message: String

    public init(_ code: Code, at path: String, row: Int? = nil, _ message: String) {
        self.code = code
        self.path = path
        self.row = row
        self.message = message
    }

    public var description: String {
        "\(path)\(row.map { " (row \($0))" } ?? ""): \(message)"
    }
}
