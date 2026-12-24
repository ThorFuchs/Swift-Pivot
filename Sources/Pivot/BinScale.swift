// SPDX-License-Identifier: Apache-2.0
import JSON

struct BinScale {
    let declared: PivotDefinition.Bins
    private let bounds: [ExactDecimal]
    private let width: ExactDecimal
    private let origin: ExactDecimal

    init(_ declared: PivotDefinition.Bins, at path: String) throws {
        self.declared = declared
        func exact(_ number: JSONNumber, _ member: String) throws -> ExactDecimal {
            guard let value = ExactDecimal(number) else {
                throw PivotError(.limitExceeded, at: "\(path).\(member)", "The number has too many digits.")
            }
            return value
        }
        switch declared.division {
        case .edges(let edges):
            guard edges.count >= 2, zip(edges, edges.dropFirst()).allSatisfy({ $0 < $1 }) else {
                throw PivotError(.contradiction, at: "\(path).edges", "Bins need at least two edges that increase strictly.")
            }
            bounds = try edges.map { try exact($0, "edges") }
            width = .zero
            origin = .zero
        case .width(let size, let start):
            guard !size.isZero, !size.isNegative else {
                throw PivotError(.contradiction, at: "\(path).width", "The width has to be positive.")
            }
            bounds = []
            width = try exact(size, "width")
            origin = try exact(start, "origin")
        }
    }

    /// The bin that contains `value`, or nil beyond the declared edges.
    func position(of value: ExactDecimal, at path: String, row: Int) throws -> Int? {
        let isLeftClosed = declared.closure == .leftClosed
        guard bounds.isEmpty else {
            if value < bounds[0] || bounds[bounds.count - 1] < value { return nil }
            // The first edge above the value (left-closed) or not below it (right-closed).
            var low = 0, high = bounds.count
            while low < high {
                let middle = (low + high) / 2
                let isAbove = isLeftClosed ? value < bounds[middle] : !(bounds[middle] < value)
                if isAbove { high = middle } else { low = middle + 1 }
            }
            return min(max(low - 1, 0), bounds.count - 2)
        }
        let offset = value - origin
        // (a, b] is [a, b) mirrored.
        let quotient = isLeftClosed ? offset.flooredQuotient(by: width) : -((-offset).flooredQuotient(by: width)) - ExactDecimal(1)
        guard let position = quotient.integer else {
            throw PivotError(.limitExceeded, at: path, row: row, "The value is too many bins away from the origin.")
        }
        return position
    }

    /// The bins to list without gaps.
    func range(covering positions: [Int], limit: Int, at path: String) throws -> Range<Int> {
        guard bounds.isEmpty else { return 0..<(bounds.count - 1) }
        guard let first = positions.min(), let last = positions.max() else { return 0..<0 }
        let (count, overflow) = last.subtractingReportingOverflow(first)
        guard !overflow, count < limit else {
            throw PivotError(.limitExceeded, at: path, "The bins between the smallest and largest value exceed the limit.")
        }
        return first..<(last + 1)
    }

    func edges(of position: Int) -> (lower: JSON, upper: JSON) {
        guard bounds.isEmpty else { return (bounds[position].json, bounds[position + 1].json) }
        let lower = origin + width * ExactDecimal(position)
        return (lower.json, (lower + width).json)
    }
}
