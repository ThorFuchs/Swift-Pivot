// SPDX-License-Identifier: Apache-2.0
import JSON

/// What to compute from a table, as a value that can be stored and shared.
/// It holds no data and names no diagram, database or user interface.
///
/// The steps always run in this order, and each is optional:
/// `filter`, `derive`, `groupBy` with `measures` (or `select`), `complete`,
/// `calculate`, `having`, `top`, `sort`, `limit`.
public struct PivotDefinition: Hashable, Sendable {
    /// Keeps the source rows that meet every condition.
    public var filter: [Condition]
    /// Adds a column to every source row.
    public var derive: [Derivation]
    /// The dimensions. One result row per combination that occurs.
    public var groupBy: [String]
    public var measures: [Measure]
    /// Passes these columns through row by row, in place of `groupBy` and `measures`.
    public var select: [String]
    /// Dimensions whose missing combinations become rows.
    public var complete: [Completion]
    /// Computes across result rows.
    public var calculate: [Calculation]
    /// Keeps the result rows that meet every condition.
    public var having: [Condition]
    public var top: Top?
    public var sort: [SortKey]
    /// Keeps the first result rows. Needs `sort`, otherwise the cut is arbitrary.
    public var limit: Int?
    /// Significant digits of a division that doesn't come out even.
    public var digits: Int

    public static let defaultDigits = 34

    public init(filter: [Condition] = [], derive: [Derivation] = [], groupBy: [String] = [], measures: [Measure] = [],
                select: [String] = [], complete: [Completion] = [], calculate: [Calculation] = [],
                having: [Condition] = [], top: Top? = nil, sort: [SortKey] = [], limit: Int? = nil,
                digits: Int = PivotDefinition.defaultDigits) {
        self.filter = filter
        self.derive = derive
        self.groupBy = groupBy
        self.measures = measures
        self.select = select
        self.complete = complete
        self.calculate = calculate
        self.having = having
        self.top = top
        self.sort = sort
        self.limit = limit
        self.digits = digits
    }

    /// A test of one column. A row without a value meets only `isMissing`
    /// and `isNotEqual`; `null` counts as no value.
    public struct Condition: Hashable, Sendable {
        public enum Test: Hashable, Sendable {
            case isEqual(JSON)
            case isNotEqual(JSON)
            case isLess(JSON)
            case isAtMost(JSON)
            case isGreater(JSON)
            case isAtLeast(JSON)
            case isOneOf([JSON])
            case isPresent
            case isMissing
        }

        public var column: String
        public var test: Test

        public init(_ column: String, _ test: Test) {
            self.column = column
            self.test = test
        }
    }

    public struct Derivation: Hashable, Sendable {
        public enum Operation: Hashable, Sendable {
            /// The interval a number falls into.
            case bin(Bins)
            /// A calendar period of an ISO 8601 date, as written: no time zone is applied.
            case datePart(DatePart)
        }

        public var name: String
        public var column: String
        public var operation: Operation

        public init(_ name: String, from column: String, _ operation: Operation) {
            self.name = name
            self.column = column
            self.operation = operation
        }
    }

    public struct Bins: Hashable, Sendable {
        public enum Division: Hashable, Sendable {
            /// Declared, strictly increasing edges.
            case edges([JSONNumber])
            /// Equal bins of `width`, one of which starts at `origin`.
            case width(JSONNumber, origin: JSONNumber)
        }

        public enum Closure: String, Hashable, Sendable, CaseIterable {
            /// `[a, b)`; the last declared bin also contains its upper edge.
            case leftClosed = "left-closed-right-open-last-closed"
            /// `(a, b]`; the first declared bin also contains its lower edge.
            case rightClosed = "left-open-right-closed-first-closed"
        }

        public enum Outside: String, Hashable, Sendable, CaseIterable {
            /// A value beyond the edges stops the evaluation.
            case reject
            /// Such rows are left out and counted in ``PivotResult/rowsOutsideBins``.
            case drop
        }

        public var division: Division
        public var closure: Closure
        public var outside: Outside
        /// The result columns of the bin's edges. By default `<name>.lower` and `<name>.upper`.
        public var lowerName: String?
        public var upperName: String?

        public init(_ division: Division, closure: Closure = .leftClosed, outside: Outside = .reject,
                    lowerName: String? = nil, upperName: String? = nil) {
            self.division = division
            self.closure = closure
            self.outside = outside
            self.lowerName = lowerName
            self.upperName = upperName
        }
    }

    public enum DatePart: String, Hashable, Sendable, CaseIterable {
        /// `2026`
        case year
        /// `2026-Q1`
        case quarter
        /// `2026-01`
        case month
        /// The ISO 8601 week, `2026-W05`. Its year can differ from the date's.
        case week
        /// `2026-01-31`
        case day
    }

    public struct Measure: Hashable, Sendable {
        public enum Operation: String, Hashable, Sendable, CaseIterable {
            /// Rows, or rows with a value when a column is named.
            case count
            case countDistinct = "count-distinct"
            case sum
            case mean
            case min
            case max
        }

        public var name: String
        public var operation: Operation
        public var column: String?
        /// The value of a group without any values. By default a count is 0
        /// and every other measure has no value.
        public var empty: JSONNumber?

        public init(_ name: String, _ operation: Operation, of column: String? = nil, empty: JSONNumber? = nil) {
            self.name = name
            self.operation = operation
            self.column = column
            self.empty = empty
        }
    }

    public struct Completion: Hashable, Sendable {
        public var column: String
        /// The domain in its order. Without it, bins run without gaps and
        /// other dimensions use the values that occur.
        public var values: [JSON]?

        public init(_ column: String, values: [JSON]? = nil) {
            self.column = column
            self.values = values
        }
    }

    public struct Calculation: Hashable, Sendable {
        public enum Operation: String, Hashable, Sendable, CaseIterable {
            /// The value divided by its partition's total.
            case share
            /// The running total in `order`.
            case cumulative
            /// 1 for the largest value. Equal values share a rank and the next one is skipped.
            case rank
            /// The value minus the one before it in `order`.
            case difference
        }

        public var name: String
        public var operation: Operation
        public var column: String
        /// The columns that partition the result rows. Empty: all rows together.
        public var within: [String]
        /// The sequence, for `cumulative` and `difference`.
        public var order: [SortKey]

        public init(_ name: String, _ operation: Operation, of column: String, within: [String] = [], order: [SortKey] = []) {
            self.name = name
            self.operation = operation
            self.column = column
            self.within = within
            self.order = order
        }
    }

    /// The members of one dimension with the largest measure.
    public struct Top: Hashable, Sendable {
        public var column: String
        public var count: Int
        /// The measure that ranks the members, evaluated over all rows of each.
        public var measure: String
        /// The label that gathers the remaining members. Their measures are
        /// computed again from the source rows, so means stay right. Without a
        /// label the members are left out, and shares still refer to the whole.
        public var others: String?

        public init(_ count: Int, of column: String, by measure: String, others: String? = nil) {
            self.count = count
            self.column = column
            self.measure = measure
            self.others = others
        }
    }

    /// Numbers sort before texts; rows without a value come last in either direction.
    public struct SortKey: Hashable, Sendable {
        public var column: String
        public var isDescending: Bool

        public init(_ column: String, descending: Bool = false) {
            self.column = column
            isDescending = descending
        }
    }
}
