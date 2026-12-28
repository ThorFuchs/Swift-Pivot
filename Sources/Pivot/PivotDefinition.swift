// SPDX-License-Identifier: Apache-2.0
import JSON

/// What to compute from a table, as a value that can be stored and shared.
/// It holds no data and names no diagram, database or user interface.
///
/// The steps always run in this order, and each is optional:
/// `unpivot`, `filter`, `derive`, `groupBy` with `measures` (or `select`),
/// `complete`, `pivot`, `calculate`, `having`, `top`, `sort`, `limit`,
/// `sequence`, `expand`, `output`.
public struct PivotDefinition: Hashable, Sendable {
    /// Turns columns into rows, before anything else.
    public var unpivot: Unpivot?
    /// Keeps the source rows that meet every condition.
    public var filter: [Condition]
    /// Adds a column to every source row.
    public var derive: [Derivation]
    /// The dimensions. One result row per combination that occurs.
    public var groupBy: [String]
    /// The values to compute for every combination of `groupBy`.
    public var measures: [Measure]
    /// Passes these columns through row by row, in place of `groupBy` and `measures`.
    public var select: [String]
    /// Dimensions whose missing combinations become rows.
    public var complete: [Completion]
    /// Turns the values of one dimension into columns.
    public var pivot: Pivot?
    /// Computes across result rows.
    public var calculate: [Calculation]
    /// Keeps the result rows that meet every condition.
    public var having: [Condition]
    /// Keeps the largest members of a dimension.
    public var top: Top?
    /// The order of the result rows. The first key counts most.
    public var sort: [SortKey]
    /// Keeps the first result rows. Needs `sort`, otherwise the cut is arbitrary.
    public var limit: Int?
    /// Replaces the rows by the equal steps in which a value moved.
    public var sequence: LevelSequence?
    /// Repeats every row as often as a column says.
    public var expand: Expansion?
    /// The columns to return, in this order. Empty: all of them.
    public var output: [Output]
    /// Significant digits of a division that doesn't come out even. With at
    /// most ``doubleDigits``, reading the result as a `Double` and writing it again loses nothing.
    public var digits: Int

    /// 34 significant digits, as many as IEEE decimal128 has.
    public static let defaultDigits = 34
    /// As many significant digits as every `Double` keeps: 15. For results that a drawing or another program reads as `Double`.
    public static let doubleDigits = 15

    /// Creates a definition. Every step can be left out, and the order of the arguments isn't the order of the steps.
    public init(unpivot: Unpivot? = nil, filter: [Condition] = [], derive: [Derivation] = [], groupBy: [String] = [], measures: [Measure] = [],
                select: [String] = [], complete: [Completion] = [], pivot: Pivot? = nil,
                calculate: [Calculation] = [], having: [Condition] = [], top: Top? = nil, sort: [SortKey] = [],
                limit: Int? = nil, sequence: LevelSequence? = nil, expand: Expansion? = nil, output: [Output] = [],
                digits: Int = PivotDefinition.defaultDigits) {
        self.unpivot = unpivot
        self.filter = filter
        self.derive = derive
        self.groupBy = groupBy
        self.measures = measures
        self.select = select
        self.complete = complete
        self.pivot = pivot
        self.calculate = calculate
        self.having = having
        self.top = top
        self.sort = sort
        self.limit = limit
        self.sequence = sequence
        self.expand = expand
        self.output = output
        self.digits = digits
    }

    /// Turns columns into rows: one row per source row and listed column.
    /// The other columns are repeated, the listed ones are gone. A missing
    /// value stays a row without a value.
    public struct Unpivot: Hashable, Sendable {
        /// One column that becomes rows.
        public struct Column: Hashable, Sendable {
            /// The column to turn.
            public var column: String
            /// What `name` says for this column. By default its name.
            public var label: JSON

            /// Names a column, with its own name as `label` unless another one is given.
            public init(_ column: String, label: JSON? = nil) {
                self.column = column
                self.label = label ?? .string(column)
            }
        }

        /// The columns that become rows, in this order.
        public var columns: [Column]
        /// The new column that says which column a value came from.
        public var name: String
        /// The new column with the values.
        public var value: String

        /// Turns `columns` into the two new columns `name` and `value`.
        public init(_ columns: [Column], name: String, value: String) {
            self.columns = columns
            self.name = name
            self.value = value
        }
    }

    /// Which rows to keep. A condition holds or doesn't, there is no third
    /// answer: `not` a test that fails for a missing value holds.
    public indirect enum Condition: Hashable, Sendable {
        /// One column meets a test.
        case column(String, Test)
        /// At least one of the conditions is met.
        case any([Condition])
        /// All of the conditions are met.
        case all([Condition])
        /// The condition isn't met.
        case not(Condition)

        /// A test of one column. A row without a value meets only `isMissing`
        /// and `isNotEqual`; `null` counts as no value. A later version can add
        /// tests, so a `switch` needs a `default`.
        public enum Test: Hashable, Sendable {
            /// Equals this value. Numbers are compared by value: 1 equals 1.0.
            case isEqual(JSON)
            /// Doesn't equal this value, or has none.
            case isNotEqual(JSON)
            /// Comes before this value. Comparing a number with a text is an error.
            case isLess(JSON)
            /// Comes before this value or equals it.
            case isAtMost(JSON)
            /// Comes after this value.
            case isGreater(JSON)
            /// Comes after this value or equals it.
            case isAtLeast(JSON)
            /// Equals one of these values.
            case isOneOf([JSON])
            /// Is a text with this text somewhere in it. Any other value is an error.
            ///
            /// The texts are compared by Unicode scalars, so an ü written as one
            /// scalar doesn't contain one written as u and a mark. `ignoresCase`
            /// replaces each scalar with its lowercase one first: Ä finds ä, but
            /// SS doesn't find ß. Every text contains the empty one.
            case contains(String, ignoresCase: Bool = false)
            /// Has a value other than `null`.
            case isPresent
            /// Is missing or `null`.
            case isMissing
        }

        /// A test of one column, the short form of ``column(_:_:)``.
        public init(_ column: String, _ test: Test) { self = .column(column, test) }
    }

    /// A new column of the source rows, computed row by row.
    public struct Derivation: Hashable, Sendable {
        /// What a derived column holds. A later version can add operations, so a `switch` needs a `default`.
        public enum Operation: Hashable, Sendable {
            /// The interval a number falls into.
            case bin(Bins)
            /// A calendar period of an ISO 8601 date, as written: no time zone is applied.
            case datePart(DatePart)
            /// The column combined with another one or a constant. Without
            /// either value, or divided by 0, there is no value.
            case arithmetic(Arithmetic, Operand)
            /// The value without its sign.
            case absolute
            /// The nearest multiple of `to`, or the next one down or up.
            case round(to: JSONNumber, Rounding = .nearest)
            /// The calendar days since another date. The times of day don't count.
            case daysSince(Since)
            /// Other values for the ones listed, such as a region for a country.
            /// Missing values stay missing, unless `null` is listed.
            case recode([Recoding], unlisted: Unlisted = .reject)
            /// One text from this column and `with`. A list, as the measure
            /// `list` makes one, counts as its items. What is missing is left out.
            case join(with: [String] = [], separator: String)
            /// The number that a text holds, such as `"170141183460469231731687303715884105727"`.
            case number
        }

        /// The date to count from.
        public enum Since: Hashable, Sendable {
            /// The date in another column of the same row.
            case column(String)
            /// `2026-01-31`, with or without a time.
            case date(String)
        }

        /// The values that become `result`.
        public struct Recoding: Hashable, Sendable {
            /// The values to replace.
            public var values: [JSON]
            /// What they become.
            public var result: JSON

            /// Replaces each of `values` by `result`.
            public init(_ values: [JSON], as result: JSON) {
                self.values = values
                self.result = result
            }
        }

        /// What becomes of a value that no recoding lists.
        public enum Unlisted: Hashable, Sendable {
            /// It stops the evaluation.
            case reject
            /// It stays as it is.
            case keep
            /// It becomes this one.
            case value(JSON)
        }

        /// The new column.
        public var name: String
        /// The column it is computed from.
        public var column: String
        /// How it is computed.
        public var operation: Operation

        /// Adds the column `name`, computed from `column`.
        public init(_ name: String, from column: String, _ operation: Operation) {
            self.name = name
            self.column = column
            self.operation = operation
        }
    }

    /// The four basic operations.
    public enum Arithmetic: String, Hashable, Sendable, CaseIterable {
        /// The value on the left is the column's, the one on the right the ``Operand``.
        case add, subtract, multiply, divide
    }

    /// The other side of an ``Arithmetic``.
    public enum Operand: Hashable, Sendable {
        /// Another column of the same row.
        case column(String)
        /// The same number for every row.
        case constant(JSONNumber)
    }

    /// What to do with a number that isn't a multiple.
    public enum Rounding: String, Hashable, Sendable, CaseIterable {
        /// To the nearest one, a half to the even one.
        case nearest
        /// To the next one towards minus infinity.
        case down
        /// To the next one towards infinity.
        case up
        /// Not at all: a value that would have to be rounded is an error.
        case exact
    }

    /// Intervals without gaps that a number is sorted into.
    public struct Bins: Hashable, Sendable {
        /// Where the bins begin and end.
        public enum Division: Hashable, Sendable {
            /// Declared, strictly increasing edges.
            case edges([JSONNumber])
            /// Equal bins of `width`, one of which starts at `origin`.
            case width(JSONNumber, origin: JSONNumber)
        }

        /// Which bin a value on an edge belongs to.
        public enum Closure: String, Hashable, Sendable, CaseIterable {
            /// `[a, b)`; the last declared bin also contains its upper edge.
            case leftClosed = "left-closed-right-open-last-closed"
            /// `(a, b]`; the first declared bin also contains its lower edge.
            case rightClosed = "left-open-right-closed-first-closed"
        }

        /// What happens to a value beyond the declared edges.
        public enum Outside: String, Hashable, Sendable, CaseIterable {
            /// A value beyond the edges stops the evaluation.
            case reject
            /// Such rows are left out and counted in ``PivotResult/rowsOutsideBins``.
            case drop
        }

        /// Where the bins begin and end.
        public var division: Division
        /// Which bin a value on an edge belongs to.
        public var closure: Closure
        /// What happens to a value beyond the declared edges.
        public var outside: Outside
        /// The result columns of the bin's edges. By default `<name>.lower` and `<name>.upper`.
        public var lowerName: String?
        /// The result column of the upper edge.
        public var upperName: String?

        /// Creates bins, by default closed on the left and refusing values beyond them.
        public init(_ division: Division, closure: Closure = .leftClosed, outside: Outside = .reject,
                    lowerName: String? = nil, upperName: String? = nil) {
            self.division = division
            self.closure = closure
            self.outside = outside
            self.lowerName = lowerName
            self.upperName = upperName
        }
    }

    /// A part of a date, either a period in time or a recurring one.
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
        /// The number 1 for January to 12.
        case monthOfYear = "month-of-year"
        /// The number 1 for Monday to 7, as in ISO 8601.
        case weekday
        /// The number 0 to 23. The date needs a time.
        case hour
        /// The number 1 to 31.
        case dayOfMonth = "day-of-month"
        /// The number 1 to 366.
        case dayOfYear = "day-of-year"
        /// The number 1 to 53 of the ISO 8601 week.
        case weekOfYear = "week-of-year"
    }

    /// One value per group.
    public struct Measure: Hashable, Sendable {
        /// How a group's values become one. A later version can add operations, so a `switch` needs a `default`.
        public enum Operation: Hashable, Sendable {
            /// Rows, or rows with a value when a column is named.
            case count
            /// Different values.
            case countDistinct
            /// The exact sum. Refused for a column that is declared as not additive.
            case sum
            /// The mean, weighted if the measure has a `weight`.
            case mean
            /// The smallest value.
            case min
            /// The largest value.
            case max
            /// The value that comes first or last in this order, such as the
            /// opening price. Two rows in the same place with different
            /// values are an error, because nothing says which one counts.
            case first(by: [SortKey])
            /// The value that comes last in this order.
            case last(by: [SortKey])
            /// The different values in ascending order, as a JSON array.
            case list
            /// The middle value, or the mean of the two in the middle.
            case median
            /// The value below which the share `probability` of the values lies.
            case quantile(probability: JSONNumber, QuantileMethod)
            /// The mean squared distance from the mean.
            case variance(Spread)
            /// The square root of the variance.
            case standardDeviation(Spread)
            /// The smallest value within `reach` interquartile ranges below the first quartile.
            case lowerWhisker(reach: JSONNumber, QuantileMethod)
            /// The largest value within `reach` interquartile ranges above the third quartile.
            case upperWhisker(reach: JSONNumber, QuantileMethod)

            /// The operation in the JSON form.
            public var name: String {
                switch self {
                case .count: "count"
                case .countDistinct: "count-distinct"
                case .sum: "sum"
                case .mean: "mean"
                case .min: "min"
                case .max: "max"
                case .first: "first"
                case .last: "last"
                case .list: "list"
                case .median: "median"
                case .quantile: "quantile"
                case .variance: "variance"
                case .standardDeviation: "standard-deviation"
                case .lowerWhisker: "lower-whisker"
                case .upperWhisker: "upper-whisker"
                }
            }
        }

        /// The new column.
        public var name: String
        /// How the values become one.
        public var operation: Operation
        /// The column with the values. Only a count can do without one.
        public var column: String?
        /// The value of a group without any values. By default a count is 0
        /// and every other measure has no value.
        public var empty: JSONNumber?
        /// The column that says how much each value counts, for a mean.
        public var weight: String?
        /// Measures only the rows of the group that meet every condition.
        public var filter: [Condition]

        /// Computes the column `name` from the values of `column`.
        public init(_ name: String, _ operation: Operation, of column: String? = nil, weight: String? = nil,
                    filter: [Condition] = [], empty: JSONNumber? = nil) {
            self.name = name
            self.operation = operation
            self.column = column
            self.weight = weight
            self.filter = filter
            self.empty = empty
        }
    }

    /// How a quantile between two values is found. The numbers are those of
    /// Hyndman and Fan (1996), which other software uses too.
    public enum QuantileMethod: String, Hashable, Sendable, CaseIterable {
        /// Always one of the values: the smallest that reaches the probability.
        case inverseCDF = "inverse-cdf-r1"
        /// Between the values at position `(n + 1) p`.
        case weibull = "weibull-r6"
        /// Between the values at position `(n - 1) p + 1`, as in R, NumPy and spreadsheets.
        case linear = "linear-r7"
    }

    /// What the values of a variance are.
    public enum Spread: String, Hashable, Sendable, CaseIterable {
        /// A sample: divided by `n - 1`. One value has no variance.
        case sample
        /// Everything there is: divided by `n`.
        case population
    }

    /// A dimension whose missing members become rows.
    public struct Completion: Hashable, Sendable {
        /// The dimension to complete.
        public var column: String
        /// The domain in its order. Without it, bins and calendar periods run
        /// without gaps and other dimensions use the values that occur.
        public var values: [JSON]?

        /// Completes `column` within `values`, or within what follows from the data.
        public init(_ column: String, values: [JSON]? = nil) {
            self.column = column
            self.values = values
        }
    }

    /// Turns the values of one dimension into columns: one row per
    /// combination of `rows`, one column per value.
    public struct Pivot: Hashable, Sendable {
        /// A value of the pivoted dimension and the column it becomes.
        public struct Heading: Hashable, Sendable {
            /// The value of the dimension.
            public var value: JSON
            /// The name of the new column.
            public var name: String

            /// Puts the rows with `value` into the column `name`.
            public init(_ value: JSON, as name: String) {
                self.value = value
                self.name = name
            }
        }

        /// The columns that stay. All others are gone afterwards.
        public var rows: [String]
        /// The dimension whose values become columns.
        public var column: String
        /// The column that fills them.
        public var value: String
        /// The new columns in their order. Another value is an error. Without
        /// them, every value that occurs becomes a column of that name.
        public var headings: [Heading]?

        /// Turns the values of `column` into columns that hold `value`.
        public init(rows: [String], column: String, value: String, headings: [Heading]? = nil) {
            self.rows = rows
            self.column = column
            self.value = value
            self.headings = headings
        }
    }

    /// A new column of the result, computed from several of its rows.
    public struct Calculation: Hashable, Sendable {
        /// What a calculated column holds. A later version can add operations, so a `switch` needs a `default`.
        public enum Operation: Hashable, Sendable {
            /// The value divided by its partition's total.
            case share
            /// What the values up to this one add up to in `order`, or their
            /// smallest, largest, product or share of the total.
            case cumulative(Accumulation = .sum)
            /// 1 for the largest or the smallest value.
            case rank(from: End = .largest, ties: Ties = .skip)
            /// The value minus the one it is compared with.
            case difference(to: Reference)
            /// The value divided by the one it is compared with. Without one, or if it is 0, there is no value.
            case ratio(to: Reference)
            /// A moving summary in `order`.
            case window(Window)
            /// The value on a common scale.
            case normalize(Normalization)
            /// Whole units in proportion to the value.
            case allocate(Allocation)
            /// The value combined with another column of the result or a constant.
            case arithmetic(Arithmetic, Operand)
            /// The value without its sign.
            case absolute
            /// The nearest multiple of `to`, or the next one down or up.
            case round(to: JSONNumber, Rounding = .nearest)
            /// A value where there is none.
            case fill(Filling)
            /// Exponential smoothing in `order`: `factor` parts of the value
            /// and the rest of the smoothed one before. It starts at the first value.
            case smooth(factor: JSONNumber)

            /// The operation in the JSON form.
            public var name: String {
                switch self {
                case .share: "share"
                case .cumulative: "cumulative"
                case .rank: "rank"
                case .difference: "difference"
                case .ratio: "ratio"
                case .window: "window"
                case .normalize: "normalize"
                case .allocate: "allocate"
                case .arithmetic(let arithmetic, _): arithmetic.rawValue
                case .absolute: "absolute"
                case .round: "round"
                case .fill: "fill"
                case .smooth: "smooth"
                }
            }
        }

        /// What a cumulative value adds to the one before.
        public enum Accumulation: String, Hashable, Sendable, CaseIterable {
            /// The sum, the smallest or the largest value so far.
            case sum, min, max
            /// Growth factors to an index, for example.
            case product
            /// The running total divided by the whole. The last one is exactly 1.
            case share
        }

        /// The end that a ranking counts from.
        public enum End: String, Hashable, Sendable, CaseIterable {
            /// Rank 1 goes to the value at this end.
            case largest, smallest
        }

        /// The ranks of equal values.
        public enum Ties: String, Hashable, Sendable, CaseIterable {
            /// The same one, and the next ones are left out: 1, 2, 2, 4.
            case skip
            /// The same one, without gaps: 1, 2, 2, 3.
            case dense
            /// The mean of their places: 1, 2.5, 2.5, 4.
            case mean
            /// Their own, by `order` and then by row: 1, 2, 3, 4.
            case distinct
        }

        /// What takes the place of a missing value.
        public enum Filling: Hashable, Sendable {
            /// The last value before it in `order`.
            case previous
            /// The first value after it in `order`.
            case next
            /// On the straight line between the two, as if the rows were
            /// equally far apart. Nothing is added before the first or after the last value.
            case linear
            /// This number.
            case value(JSONNumber)
        }

        /// What a value is compared with.
        public enum Reference: Hashable, Sendable {
            /// The value this many rows earlier in `order`.
            case previous(Int = 1)
            /// The partition's first value in `order`.
            case first
            /// The value of the partition's only row that meets the condition.
            case row(Condition)
            /// Another column of the same row.
            case column(String)
        }

        /// A range of rows around each row.
        public struct Window: Hashable, Sendable {
            /// The summary of a window's values.
            public enum Function: String, Hashable, Sendable, CaseIterable {
                /// Works on the values in the window; `count` says how many there are.
                case count, sum, mean, min, max, median
            }

            /// The summary of the values.
            public var function: Function
            /// How many rows before the current one belong to the window.
            public var preceding: Int
            /// How many rows after the current one belong to the window.
            public var following: Int
            /// Whether to compute from the values there are. Otherwise a window
            /// that reaches beyond the partition or lacks a value has none.
            public var allowsPartial: Bool

            /// Creates a window that includes the current row.
            public init(_ function: Function, preceding: Int = 0, following: Int = 0, allowsPartial: Bool = false) {
                self.function = function
                self.preceding = preceding
                self.following = following
                self.allowsPartial = allowsPartial
            }
        }

        /// The common scale.
        public enum Normalization: Hashable, Sendable {
            /// 0 for the partition's smallest value, 1 for its largest.
            case minMax
            /// 1 for the partition's largest value. It has to be positive.
            case largest
            /// The distance from the partition's mean in standard deviations.
            case zScore(Spread)
            /// 0 and 1 where they are declared. A value beyond them is an error.
            case domains([Domain])
        }

        /// The two values that become 0 and 1.
        public struct Domain: Hashable, Sendable {
            /// The partition it holds for: one value per column of `within`.
            public var partition: [JSON]
            /// The value that becomes 0. It may be the larger one, where less is better.
            public var zero: JSONNumber
            /// The value that becomes 1.
            public var one: JSONNumber

            /// Declares the scale of one partition, or of all rows if `partition` is empty.
            public init(for partition: [JSON] = [], zero: JSONNumber, one: JSONNumber) {
                self.partition = partition
                self.zero = zero
                self.one = one
            }
        }

        /// How values become whole units.
        public enum Allocation: Hashable, Sendable {
            /// Distributes this many units over the partition by the largest
            /// remainder. Of equal remainders, the earlier row gets the unit.
            case units(Int)
            /// One unit for this much of the value.
            case unitSize(JSONNumber, Rounding)
        }

        /// The new column.
        public var name: String
        /// How it is computed.
        public var operation: Operation
        /// The column it is computed from.
        public var column: String
        /// The columns that partition the result rows. Empty: all rows together.
        public var within: [String]
        /// The sequence, for everything that looks at neighbouring rows.
        public var order: [SortKey]

        /// Adds the column `name`, computed from `column` within each partition.
        public init(_ name: String, _ operation: Operation, of column: String, within: [String] = [], order: [SortKey] = []) {
            self.name = name
            self.operation = operation
            self.column = column
            self.within = within
            self.order = order
        }
    }

    /// Replaces the rows by the steps of equal size that a value took: a
    /// ladder that ignores how long each step lasted. Rows without a value
    /// are passed over.
    public struct LevelSequence: Hashable, Sendable {
        /// The column with the value that moves.
        public var column: String
        /// The columns that partition the rows. They stay, all others are gone.
        public var within: [String]
        /// The sequence of the rows, usually by date.
        public var order: [SortKey]
        /// The size of a step. It has to be positive.
        public var step: JSONNumber
        /// How many steps back it takes to turn around. After a rise to 14 in
        /// steps of 2, one step turns at 12, from 14 to 12; two steps turn at
        /// 10, from 12 to 10.
        public var reversal: Int
        /// Where the ladder starts. By default at the first value.
        public var start: JSONNumber?
        /// The new columns.
        public var index: String
        /// The new column with the value where a step begins.
        public var open: String
        /// The new column with the value where a step ends.
        public var close: String

        /// Creates the ladder of `column`.
        public init(of column: String, within: [String] = [], order: [SortKey], step: JSONNumber, reversal: Int,
                    start: JSONNumber? = nil, index: String = "index", open: String = "open", close: String = "close") {
            self.column = column
            self.within = within
            self.order = order
            self.step = step
            self.reversal = reversal
            self.start = start
            self.index = index
            self.open = open
            self.close = close
        }
    }

    /// Repeats every row as often as a column says, with a position from 0.
    public struct Expansion: Hashable, Sendable {
        /// Places the positions on a grid, row by row.
        public struct Grid: Hashable, Sendable {
            /// How many places a row of the grid has.
            public var columns: Int
            /// The new columns with the place, counted from 0.
            public var row: String
            /// The new column with the place within a row of the grid.
            public var column: String

            /// Creates a grid that is `columns` wide and as high as it has to be.
            public init(columns: Int, row: String = "row", column: String = "column") {
                self.columns = columns
                self.row = row
                self.column = column
            }
        }

        /// The column with the whole number of repetitions.
        public var column: String
        /// The new column with the position, counted from 0.
        public var position: String
        /// Counts on through all rows with the same values here, and through
        /// all rows if it is empty. `nil`: every row starts at 0.
        public var within: [String]?
        /// The grid to place the positions on.
        public var grid: Grid?

        /// Repeats each row as often as `column` says.
        public init(by column: String, position: String = "position", within: [String]? = nil, grid: Grid? = nil) {
            self.column = column
            self.position = position
            self.within = within
            self.grid = grid
        }
    }

    /// A column to return.
    public struct Output: Hashable, Sendable {
        /// The column of the result so far.
        public var column: String
        /// The name to return it under.
        public var name: String

        /// Returns `column`, under another name if one is given.
        public init(_ column: String, as name: String? = nil) {
            self.column = column
            self.name = name ?? column
        }
    }

    /// The members of one dimension with the largest measure.
    public struct Top: Hashable, Sendable {
        /// The dimension whose members are ranked.
        public var column: String
        /// How many members to keep.
        public var count: Int
        /// The measure that ranks the members, evaluated over all rows of each.
        public var measure: String
        /// The label that gathers the remaining members. Their measures are
        /// computed again from the source rows, so means stay right. Without a
        /// label the members are left out, and shares still refer to the whole.
        public var others: String?

        /// Keeps the `count` members of `column` with the largest `measure`.
        public init(_ count: Int, of column: String, by measure: String, others: String? = nil) {
            self.count = count
            self.column = column
            self.measure = measure
            self.others = others
        }
    }

    /// Numbers sort before texts; rows without a value come last in either direction.
    public struct SortKey: Hashable, Sendable {
        /// The column to sort by.
        public var column: String
        /// Whether the largest value comes first.
        public var isDescending: Bool

        /// Sorts by `column`, ascending unless `descending` is set.
        public init(_ column: String, descending: Bool = false) {
            self.column = column
            isDescending = descending
        }
    }
}
