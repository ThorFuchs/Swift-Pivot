// SPDX-License-Identifier: Apache-2.0
import JSON
import Pivot

/// One estimate from a table, as a value that can be stored and shared.
///
/// Every choice that changes the numbers is part of the definition: nothing
/// depends on an unnamed convention, and random draws depend only on the seed.
public struct StatisticsDefinition: Hashable, Sendable {
    /// The columns that split the rows. Each group is estimated for itself.
    public var within: [String]
    public var operation: Operation
    /// The columns to return, in this order. Empty: all of them.
    public var output: [PivotDefinition.Output]
    /// Significant digits of computed numbers. Beyond about 13, platforms can differ.
    public var digits: Int

    public static let defaultDigits = 12

    public init(_ operation: Operation, within: [String] = [], output: [PivotDefinition.Output] = [],
                digits: Int = StatisticsDefinition.defaultDigits) {
        self.operation = operation
        self.within = within
        self.output = output
        self.digits = digits
    }

    public enum Operation: Hashable, Sendable {
        /// A smooth density: `x`, `density`.
        case density(Density)
        /// The density of two columns together: `x`, `y`, `density`.
        case jointDensity(JointDensity)
        /// An estimate and its interval: `count`, `estimate`, `lower`, `upper`.
        case interval(Interval)
        /// A least-squares line: `x`, `estimate`, and with a band `lower`, `upper`.
        case regression(Regression)
        /// Two distributions at the same probabilities: `probability`, `x` for the reference, `y`.
        case quantile(QuantilePairs)
        /// Every pair of columns: `row`, `column`, `correlation`, `count`.
        case correlation(Correlation)
        /// Repeated draws: `frame`, `value`.
        case sampling(Sampling)
    }

    /// A Gaussian kernel density estimate. The area under each group's curve is 1.
    public struct Density: Hashable, Sendable {
        public enum Bandwidth: Hashable, Sendable {
            /// The standard deviation of the kernel, in units of the column.
            case fixed(JSONNumber)
            /// 0.9 · min(s, IQR / 1.34) · n^(−1/5), as `bw.nrd0` in R.
            case silverman
            /// 1.06 · min(s, IQR / 1.34) · n^(−1/5), as `bw.nrd` in R.
            case scott
        }

        public var column: String
        /// How much each row counts. Needs a fixed bandwidth.
        public var weight: String?
        public var bandwidth: Bandwidth
        /// How many equally spaced places to evaluate. All groups share them.
        public var points: Int
        /// The first and last place. By default three bandwidths beyond the values of all groups.
        public var from: JSONNumber?
        public var to: JSONNumber?
        /// Adds the column `reference`: the normal density with each group's mean and sample standard deviation.
        public var comparesWithNormal: Bool

        public init(of column: String, weight: String? = nil, bandwidth: Bandwidth, points: Int = 128,
                    from: JSONNumber? = nil, to: JSONNumber? = nil, comparesWithNormal: Bool = false) {
            self.column = column
            self.weight = weight
            self.bandwidth = bandwidth
            self.points = points
            self.from = from
            self.to = to
            self.comparesWithNormal = comparesWithNormal
        }
    }

    public struct JointDensity: Hashable, Sendable {
        public enum Bandwidth: Hashable, Sendable {
            case fixed(x: JSONNumber, y: JSONNumber)
            /// s · n^(−1/6) for each column.
            case scott
        }

        public var x: String
        public var y: String
        public var weight: String?
        public var bandwidth: Bandwidth
        /// Places along each side of the square grid.
        public var points: Int

        public init(x: String, y: String, weight: String? = nil, bandwidth: Bandwidth, points: Int = 64) {
            self.x = x
            self.y = y
            self.weight = weight
            self.bandwidth = bandwidth
            self.points = points
        }
    }

    public struct Interval: Hashable, Sendable {
        public enum Method: Hashable, Sendable {
            /// The mean and its confidence interval by Student's t distribution.
            case meanT
            /// The mean and the interval for one further observation, for normally distributed values.
            case predictionT
            /// The mean of resampled rows, between its percentiles.
            case meanBootstrap(resamples: Int, seed: UInt64)
            /// The median of resampled rows, between its percentiles.
            case medianBootstrap(resamples: Int, seed: UInt64)
            /// The share of ones, or of `true`, with Wilson's score interval.
            case proportionWilson
        }

        public var column: String
        public var method: Method
        /// The confidence, such as 0.95.
        public var level: JSONNumber

        public init(of column: String, _ method: Method, level: JSONNumber) {
            self.column = column
            self.method = method
            self.level = level
        }
    }

    public struct Regression: Hashable, Sendable {
        public enum Band: String, Hashable, Sendable, CaseIterable {
            /// Where the line itself lies.
            case mean
            /// Where a further observation lies.
            case prediction
        }

        public enum Places: Hashable, Sendable {
            /// Equally spaced over the x values of each group.
            case points(Int)
            /// These, which may lie beyond the values: a forecast.
            case at([JSONNumber])
        }

        public var x: String
        public var y: String
        public var places: Places
        public var band: Band?
        /// The confidence of the band.
        public var level: JSONNumber?

        public init(x: String, y: String, places: Places = .points(50)) {
            self.x = x
            self.y = y
            self.places = places
        }

        public init(x: String, y: String, places: Places = .points(50), band: Band, level: JSONNumber) {
            self.init(x: x, y: y, places: places)
            self.band = band
            self.level = level
        }
    }

    public struct QuantilePairs: Hashable, Sendable {
        public enum Reference: Hashable, Sendable {
            /// The normal distribution with the group's mean and sample standard deviation.
            case normal
            /// Another column.
            case column(String)
            /// The group with this value in the only column of `within`. It isn't compared with itself.
            case group(JSON)
        }

        public enum Probabilities: Hashable, Sendable {
            /// (i − 0.5) / n for i from 1 to n.
            case points(Int)
            case values([JSONNumber])
        }

        public var column: String
        public var reference: Reference
        public var probabilities: Probabilities
        public var method: PivotDefinition.QuantileMethod

        public init(of column: String, against reference: Reference, probabilities: Probabilities,
                    method: PivotDefinition.QuantileMethod) {
            self.column = column
            self.reference = reference
            self.probabilities = probabilities
            self.method = method
        }
    }

    public struct Correlation: Hashable, Sendable {
        public enum Method: String, Hashable, Sendable, CaseIterable {
            case pearson
            /// Pearson's coefficient of the ranks. Equal values share their mean rank.
            case spearman
        }

        public enum Missing: String, Hashable, Sendable, CaseIterable {
            /// Each pair of columns uses the rows with both values.
            case completePairs = "complete-pairs"
            /// Only rows with a value in every column are used.
            case completeRows = "complete-rows"
            /// A missing value is an error.
            case refuse
        }

        public var columns: [String]
        public var method: Method
        public var missing: Missing

        public init(of columns: [String], method: Method, missing: Missing) {
            self.columns = columns
            self.method = method
            self.missing = missing
        }
    }

    public struct Sampling: Hashable, Sendable {
        public enum Method: String, Hashable, Sendable, CaseIterable {
            /// Rows drawn with replacement.
            case bootstrap
            /// Rows drawn without replacement within a frame.
            case subsample
            /// Numbers from the normal distribution with the group's mean and sample standard deviation.
            case normal
        }

        public var column: String
        public var method: Method
        public var frames: Int
        /// Values per frame. By default as many as the group has.
        public var size: Int?
        public var seed: UInt64

        public init(of column: String, _ method: Method, frames: Int, size: Int? = nil, seed: UInt64) {
            self.column = column
            self.method = method
            self.frames = frames
            self.size = size
            self.seed = seed
        }
    }
}

public struct StatisticsResult: Hashable, Sendable {
    /// What was estimated, one row per place, group or draw. Rows name the source rows of their group.
    public var table: PivotResult
    /// One row per group: how many values it has and what was fitted to them, such as `bandwidth` or `slope`.
    public var groups: PivotResult
    /// The method in words, for a caption.
    public var method: String
    /// Source rows left out because they lack a value.
    public var rowsWithoutValue: Int
}
