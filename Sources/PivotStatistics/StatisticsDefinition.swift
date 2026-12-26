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
    /// What to estimate, and by which method.
    public var operation: Operation
    /// The columns to return, in this order. Empty: all of them.
    public var output: [PivotDefinition.Output]
    /// Significant digits of computed numbers. Beyond about 13, platforms can differ.
    public var digits: Int

    /// 12 significant digits, on which all platforms agree.
    public static let defaultDigits = 12

    /// Creates a definition of one estimate.
    public init(_ operation: Operation, within: [String] = [], output: [PivotDefinition.Output] = [],
                digits: Int = StatisticsDefinition.defaultDigits) {
        self.operation = operation
        self.within = within
        self.output = output
        self.digits = digits
    }

    /// A later version can add operations and methods, so a `switch` needs a `default`.
    public enum Operation: Hashable, Sendable {
        /// A smooth density: `x`, `density`.
        case density(Density)
        /// The density of two columns together: `x`, `y`, `density`.
        case jointDensity(JointDensity)
        /// An estimate and its interval: `count`, `estimate`, `lower`, `upper`.
        case interval(Interval)
        /// A least-squares line or polynomial: `x`, `estimate`, and with a band `lower`, `upper`.
        case regression(Regression)
        /// A smooth curve through a cloud of points: `x`, `estimate`.
        case loess(Loess)
        /// Equally wide bins whose number follows a rule: `lower`, `upper`, `count`, `share`, `density`.
        case histogram(Histogram)
        /// How well a score tells two classes apart: `order` from 0, `threshold`,
        /// `false-positive-rate`, `true-positive-rate`, `precision`.
        case roc(ReceiverOperatingCharacteristic)
        /// Two distributions at the same probabilities: `probability`, `x` for the reference, `y`.
        case quantile(QuantilePairs)
        /// Every pair of columns: `row`, `column`, `correlation`, `count`.
        case correlation(Correlation)
        /// Repeated draws: `frame`, `value`.
        case sampling(Sampling)
    }

    /// A Gaussian kernel density estimate. The area under each group's curve is 1.
    public struct Density: Hashable, Sendable {
        /// How wide the kernel is: wider is smoother.
        public enum Bandwidth: Hashable, Sendable {
            /// The standard deviation of the kernel, in units of the column.
            case fixed(JSONNumber)
            /// 0.9 · min(s, IQR / 1.34) · n^(−1/5), as `bw.nrd0` in R.
            case silverman
            /// 1.06 · min(s, IQR / 1.34) · n^(−1/5), as `bw.nrd` in R.
            case scott
        }

        /// The column with the values.
        public var column: String
        /// How much each row counts. Needs a fixed bandwidth.
        public var weight: String?
        /// How wide the kernel is.
        public var bandwidth: Bandwidth
        /// How many equally spaced places to evaluate. All groups share them.
        public var points: Int
        /// The first and last place. By default three bandwidths beyond the values of all groups.
        public var from: JSONNumber?
        /// The last place. By default three bandwidths beyond the largest value.
        public var to: JSONNumber?
        /// Adds the column `reference`: the normal density with each group's mean and sample standard deviation.
        public var comparesWithNormal: Bool

        /// Estimates the density of `column`.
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

    /// A Gaussian kernel density estimate over two columns, on a square grid.
    public struct JointDensity: Hashable, Sendable {
        /// How wide the kernel is in either direction.
        public enum Bandwidth: Hashable, Sendable {
            /// The standard deviations of the kernel, in units of the columns.
            case fixed(x: JSONNumber, y: JSONNumber)
            /// s · n^(−1/6) for each column.
            case scott
        }

        /// The column on the horizontal axis.
        public var x: String
        /// The column on the vertical axis.
        public var y: String
        /// How much each row counts. Needs a fixed bandwidth.
        public var weight: String?
        /// How wide the kernel is in either direction.
        public var bandwidth: Bandwidth
        /// Places along each side of the square grid.
        public var points: Int

        /// Estimates the density of `x` and `y` together.
        public init(x: String, y: String, weight: String? = nil, bandwidth: Bandwidth, points: Int = 64) {
            self.x = x
            self.y = y
            self.weight = weight
            self.bandwidth = bandwidth
            self.points = points
        }
    }

    /// An estimate for each group with the interval around it.
    public struct Interval: Hashable, Sendable {
        /// What is estimated, and how its interval is found.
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

        /// The column with the values.
        public var column: String
        /// What is estimated, and how its interval is found.
        public var method: Method
        /// The confidence, such as 0.95.
        public var level: JSONNumber

        /// Estimates from the values of `column`.
        public init(of column: String, _ method: Method, level: JSONNumber) {
            self.column = column
            self.method = method
            self.level = level
        }
    }

    /// A line or polynomial by least squares, with an optional band.
    public struct Regression: Hashable, Sendable {
        /// What the band around the line covers.
        public enum Band: String, Hashable, Sendable, CaseIterable {
            /// Where the line itself lies.
            case mean
            /// Where a further observation lies.
            case prediction
        }

        /// Where to evaluate the curve.
        public enum Places: Hashable, Sendable {
            /// Equally spaced over the x values of each group.
            case points(Int)
            /// These, which may lie beyond the values: a forecast.
            case at([JSONNumber])
        }

        /// The column that explains.
        public var x: String
        /// The column to explain.
        public var y: String
        /// 1 is a line, 2 a parabola, at most 5.
        public var degree: Int
        /// Where to evaluate the line.
        public var places: Places
        /// What the band around the line covers. `nil`: no band.
        public var band: Band?
        /// The confidence of the band.
        public var level: JSONNumber?

        /// Fits `y` to `x`, without a band.
        public init(x: String, y: String, degree: Int = 1, places: Places = .points(50)) {
            self.x = x
            self.y = y
            self.degree = degree
            self.places = places
        }

        /// Fits `y` to `x`, with a band of the confidence `level`.
        public init(x: String, y: String, degree: Int = 1, places: Places = .points(50), band: Band, level: JSONNumber) {
            self.init(x: x, y: y, degree: degree, places: places)
            self.band = band
            self.level = level
        }
    }

    /// Cleveland's locally weighted lines with tricube weights, as `lowess` in R and statsmodels.
    public struct Loess: Hashable, Sendable {
        /// The column that explains.
        public var x: String
        /// The column to explain.
        public var y: String
        /// The share of a group's rows that each line is fitted to, above 0 and at most 1.
        public var span: JSONNumber
        /// How often rows far from the curve lose weight. 0 lets outliers count fully.
        public var iterations: Int
        /// Within the x values of the group: the curve says nothing beyond them.
        public var places: Regression.Places

        /// Smooths `y` over `x`.
        public init(x: String, y: String, span: JSONNumber, iterations: Int = 3, places: Regression.Places = .points(50)) {
            self.x = x
            self.y = y
            self.span = span
            self.iterations = iterations
            self.places = places
        }
    }

    /// All groups share the bins, which reach from the smallest to the largest value.
    public struct Histogram: Hashable, Sendable {
        /// How many bins there are, as a number or by a rule.
        public enum Bins: Hashable, Sendable {
            /// This many.
            case count(Int)
            /// log₂ n + 1 bins, for roughly normal values.
            case sturges
            /// Bins 3.49 · s · n^(−1/3) wide.
            case scott
            /// Bins 2 · IQR · n^(−1/3) wide, which outliers don't disturb.
            case freedmanDiaconis
        }

        /// The column with the values.
        public var column: String
        /// The rules round the number of bins up, as NumPy does.
        public var bins: Bins
        /// Which bin a value on an edge belongs to.
        public var closure: PivotDefinition.Bins.Closure

        /// Counts the values of `column` in bins.
        public init(of column: String, bins: Bins, closure: PivotDefinition.Bins.Closure = .leftClosed) {
            self.column = column
            self.bins = bins
            self.closure = closure
        }
    }

    /// One row per threshold from strict to lenient, after a first row at (0, 0) without a threshold.
    public struct ReceiverOperatingCharacteristic: Hashable, Sendable {
        /// Higher means more likely positive.
        public var score: String
        /// The column with the class of each row.
        public var label: String
        /// The label of the positive class. Every other label is negative.
        public var positive: JSON

        /// Compares the `score` of the rows labelled `positive` with that of all others.
        public init(score: String, label: String, positive: JSON) {
            self.score = score
            self.label = label
            self.positive = positive
        }
    }

    /// The quantiles of two distributions at the same probabilities, for a Q-Q plot.
    public struct QuantilePairs: Hashable, Sendable {
        /// What the values are compared with.
        public enum Reference: Hashable, Sendable {
            /// The normal distribution with the group's mean and sample standard deviation.
            case normal
            /// Another column.
            case column(String)
            /// The group with this value in the only column of `within`. It isn't compared with itself.
            case group(JSON)
        }

        /// The probabilities to compare at.
        public enum Probabilities: Hashable, Sendable {
            /// (i − 0.5) / n for i from 1 to n.
            case points(Int)
            /// These, each between 0 and 1.
            case values([JSONNumber])
        }

        /// The column with the values.
        public var column: String
        /// What the values are compared with.
        public var reference: Reference
        /// The probabilities to compare at.
        public var probabilities: Probabilities
        /// How a quantile between two values is found.
        public var method: PivotDefinition.QuantileMethod

        /// Compares the quantiles of `column` with those of `reference`.
        public init(of column: String, against reference: Reference, probabilities: Probabilities,
                    method: PivotDefinition.QuantileMethod) {
            self.column = column
            self.reference = reference
            self.probabilities = probabilities
            self.method = method
        }
    }

    /// The correlation of every pair of columns.
    public struct Correlation: Hashable, Sendable {
        /// The coefficient.
        public enum Method: String, Hashable, Sendable, CaseIterable {
            /// Pearson's coefficient, for a linear relation.
            case pearson
            /// Pearson's coefficient of the ranks. Equal values share their mean rank.
            case spearman
            /// Kendall's τ-b, from the pairs of rows that agree on the order.
            case kendall
        }

        /// What to do with rows that lack a value.
        public enum Missing: String, Hashable, Sendable, CaseIterable {
            /// Each pair of columns uses the rows with both values.
            case completePairs = "complete-pairs"
            /// Only rows with a value in every column are used.
            case completeRows = "complete-rows"
            /// A missing value is an error.
            case refuse
        }

        /// The columns to compare, at least two.
        public var columns: [String]
        /// The coefficient.
        public var method: Method
        /// What to do with rows that lack a value.
        public var missing: Missing

        /// Correlates every pair of `columns`.
        public init(of columns: [String], method: Method, missing: Missing) {
            self.columns = columns
            self.method = method
            self.missing = missing
        }
    }

    /// Repeated random draws, the same for the same seed on every platform.
    public struct Sampling: Hashable, Sendable {
        /// Where the drawn values come from.
        public enum Method: String, Hashable, Sendable, CaseIterable {
            /// Rows drawn with replacement.
            case bootstrap
            /// Rows drawn without replacement within a frame.
            case subsample
            /// Numbers from the normal distribution with the group's mean and sample standard deviation.
            case normal
        }

        /// The column with the values.
        public var column: String
        /// Where the drawn values come from.
        public var method: Method
        /// How many times to draw.
        public var frames: Int
        /// Values per frame. By default as many as the group has.
        public var size: Int?
        /// The start of the random numbers. The same seed gives the same draws.
        public var seed: UInt64

        /// Draws `frames` times from the values of `column`.
        public init(of column: String, _ method: Method, frames: Int, size: Int? = nil, seed: UInt64) {
            self.column = column
            self.method = method
            self.frames = frames
            self.size = size
            self.seed = seed
        }
    }
}

/// An estimate, with what was fitted and the method in words.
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
