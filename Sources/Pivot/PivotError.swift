// SPDX-License-Identifier: Apache-2.0

/// Why a definition can't be read or evaluated. Nothing is skipped or guessed
/// silently: an evaluation returns a complete result or throws this.
public struct PivotError: Error, Hashable, Sendable, CustomStringConvertible {
    /// The kind of mistake. A later version can add kinds, so a `switch` needs a `default`.
    public struct Code: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
        /// The code in lower camel case, stable across versions.
        public var rawValue: String
        /// A code by its name.
        public init(rawValue: String) { self.rawValue = rawValue }
        /// The code's name.
        public var description: String { rawValue }

        /// The definition's JSON has the wrong shape.
        public static let malformedDefinition = Code(rawValue: "malformedDefinition")
        /// Steps of the definition contradict each other.
        public static let contradiction = Code(rawValue: "contradiction")
        /// A step names a column that doesn't exist at that point.
        public static let unknownColumn = Code(rawValue: "unknownColumn")
        /// Two columns would have the same name.
        public static let duplicateColumn = Code(rawValue: "duplicateColumn")
        /// A value has a type the step can't use, such as text in a sum.
        public static let wrongType = Code(rawValue: "wrongType")
        /// A text isn't a calendar date.
        public static let invalidDate = Code(rawValue: "invalidDate")
        /// A value lies outside the declared bins or domain.
        public static let outsideDomain = Code(rawValue: "outsideDomain")
        /// There are too few values, or none that differ, for the method.
        public static let tooFewValues = Code(rawValue: "tooFewValues")
        /// The step adds values that are declared not to add up.
        public static let notAdditive = Code(rawValue: "notAdditive")
        /// The input or result is larger than the limits allow.
        public static let limitExceeded = Code(rawValue: "limitExceeded")
    }

    /// The kind of mistake, to act on in code.
    public var code: Code
    /// Where in the definition, such as `measures[0].column`.
    public var path: String
    /// The source row the value came from, counted from 0.
    public var row: Int?
    /// What is wrong, in English, for whoever wrote the definition.
    public var message: String

    /// Creates an error at a place in the definition.
    public init(_ code: Code, at path: String, row: Int? = nil, _ message: String) {
        self.code = code
        self.path = path
        self.row = row
        self.message = message
    }

    /// The place, the row and the message in one line.
    public var description: String {
        "\(path)\(row.map { " (row \($0))" } ?? ""): \(message)"
    }
}
