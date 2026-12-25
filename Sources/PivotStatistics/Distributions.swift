// SPDX-License-Identifier: Apache-2.0
import Foundation

enum Normal {
    static func density(_ z: Double) -> Double { exp(-z * z / 2) / (2 * Double.pi).squareRoot() }

    /// The value below which the share `p` lies, for 0 < p < 1.
    ///
    /// Acklam's rational approximation, then one step of Halley's method,
    /// which brings the error of 1e-9 down to that of a `Double`.
    static func quantile(_ p: Double) -> Double {
        let a = [-3.969683028665376e+01, 2.209460984245205e+02, -2.759285104469687e+02, 1.383577518672690e+02,
                 -3.066479806614716e+01, 2.506628277459239e+00]
        let b = [-5.447609879822406e+01, 1.615858368580409e+02, -1.556989798598866e+02, 6.680131188771972e+01, -1.328068155288572e+01, 1]
        let c = [-7.784894002430293e-03, -3.223964580411365e-01, -2.400758277161838e+00, -2.549732539343734e+00,
                 4.374664141464968e+00, 2.938163982698783e+00]
        let d = [7.784695709041462e-03, 3.224671290700398e-01, 2.445134137142996e+00, 3.754408661907416e+00, 1]
        func polynomial(_ terms: [Double], _ x: Double) -> Double { terms.reduce(0) { $0 * x + $1 } }
        // The upper half mirrors the lower one, where small shares keep their digits.
        guard p <= 0.5 else { return -quantile(1 - p) }
        var x: Double
        if p < 0.02425 {
            let q = (-2 * log(p)).squareRoot()
            x = polynomial(c, q) / polynomial(d, q)
        } else {
            let q = p - 0.5
            x = polynomial(a, q * q) * q / polynomial(b, q * q)
        }
        let error = erfc(-x / 2.0.squareRoot()) / 2 - p
        let step = error / density(x)
        x -= step / (1 + x * step / 2)
        return x
    }
}

enum StudentT {
    /// The value that a t distributed number exceeds in absolute terms with
    /// the probability `1 - level`.
    static func critical(level: Double, degreesOfFreedom n: Double) -> Double {
        if n >= 1_000 {
            // The gamma functions of large numbers cancel out digits; the expansion around the normal quantile doesn't.
            let z = -Normal.quantile((1 - level) / 2), s = z * z
            let first = z * (s + 1) / 4
            let second = z * ((5 * s + 16) * s + 3) / 96
            let third = z * (((3 * s + 19) * s + 17) * s - 15) / 384
            let fourth = z * ((((79 * s + 776) * s + 1482) * s - 1920) * s - 945) / 92_160
            return z + (first + (second + (third + fourth / n) / n) / n) / n
        }
        // P(|T| > t) = I(n / (n + t²); n/2, 1/2), which falls as t grows.
        let tail = 1 - level
        func excess(_ t: Double) -> Double { regularizedBeta(n / (n + t * t), n / 2, 0.5) - tail }
        var low = 0.0, high = 1.0
        while excess(high) > 0 { (low, high) = (high, high * 2) }
        while true {
            let middle = (low + high) / 2
            guard middle > low, middle < high else { return middle }
            if excess(middle) > 0 { low = middle } else { high = middle }
        }
    }

    /// The regularized incomplete beta function by its continued fraction (Lentz's method).
    static func regularizedBeta(_ x: Double, _ a: Double, _ b: Double) -> Double {
        guard x > 0 else { return 0 }
        guard x < 1 else { return 1 }
        // The fraction converges fast on one side of the mean; the other side mirrors it.
        return x < (a + 1) / (a + b + 2) ? continuedFraction(x, a, b) : 1 - continuedFraction(1 - x, b, a)
    }

    private static func continuedFraction(_ x: Double, _ a: Double, _ b: Double) -> Double {
        let front = exp(logGamma(a + b) - logGamma(a) - logGamma(b) + a * log(x) + b * log1p(-x)) / a
        let tiny = 1e-300
        func guarded(_ value: Double) -> Double { abs(value) < tiny ? tiny : value }
        var c = 1.0, d = 1 / guarded(1 - (a + b) * x / (a + 1)), fraction = d
        for m in 1...10_000 {
            let m = Double(m)
            let even = m * (b - m) * x / ((a + 2 * m - 1) * (a + 2 * m))
            d = 1 / guarded(1 + even * d)
            c = guarded(1 + even / c)
            fraction *= c * d
            let odd = -(a + m) * (a + b + m) * x / ((a + 2 * m) * (a + 2 * m + 1))
            d = 1 / guarded(1 + odd * d)
            c = guarded(1 + odd / c)
            fraction *= c * d
            if abs(c * d - 1) < 1e-16 { break }
        }
        return front * fraction
    }

    /// The logarithm of the gamma function for positive numbers. The system's
    /// writes the sign to a global variable, which isn't safe across threads.
    static func logGamma(_ x: Double) -> Double {
        // Stirling's series is exact to a Double from about 10 on.
        var x = x, shift = 0.0
        while x < 15 {
            shift += log(x)
            x += 1
        }
        let square = 1 / (x * x)
        let series = (1.0 / 12 - square * (1.0 / 360 - square * (1.0 / 1260 - square * (1.0 / 1680 - square / 1188)))) / x
        return (x - 0.5) * log(x) - x + log(2 * Double.pi) / 2 + series - shift
    }
}

/// SplitMix64. The numbers for a seed are part of what a definition means, so
/// neither they nor the way they are used below may change.
struct SeededRandom {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    private mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// An integer from 0 to `count - 1`, each equally likely.
    mutating func index(below count: Int) -> Int {
        let bound = UInt64(count)
        let rejected = (0 &- bound) % bound
        while true {
            let (high, low) = next().multipliedFullWidth(by: bound)
            if low >= rejected { return Int(high) }
        }
    }

    /// Between 0 and 1, never either of them.
    mutating func fraction() -> Double { (Double(next() >> 11) + 0.5) / 0x1p53 }
}
