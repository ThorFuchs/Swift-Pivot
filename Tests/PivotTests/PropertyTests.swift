// SPDX-License-Identifier: Apache-2.0
import JSON
import Testing
@testable import Pivot

/// SplitMix64, so that a failure can be repeated.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Suite("Properties")
struct PropertyTests {
    @Test func arithmeticAgreesWithIntegers() throws {
        var random = SeededGenerator(state: 1)
        for _ in 0..<5_000 {
            let bits = Int.random(in: 1...62, using: &random)
            let a = Int.random(in: -(1 << bits)...(1 << bits), using: &random)
            let b = Int.random(in: -(1 << (bits / 2))...(1 << (bits / 2)), using: &random)
            func text(_ value: some BinaryInteger) throws -> JSON { try .number(parsing: String(value)) }
            #expect(try (ExactDecimal(a) + ExactDecimal(b)).json(at: "") == text(Int128(a) + Int128(b)))
            #expect(try (ExactDecimal(a) - ExactDecimal(b)).json(at: "") == text(Int128(a) - Int128(b)))
            #expect(try (ExactDecimal(a) * ExactDecimal(b)).json(at: "") == text(Int128(a) * Int128(b)))
            #expect((ExactDecimal(a) < ExactDecimal(b)) == (a < b))
            #expect(ExactDecimal(a).integer == a)
            guard b != 0 else { continue }
            let positive = abs(b)
            let floored = a >= 0 ? a / positive : -((-a + positive - 1) / positive)
            #expect(ExactDecimal(a).flooredQuotient(by: ExactDecimal(positive)).integer == floored)

            // |a - q·b| is at most half a unit of the last of 20 digits.
            let quotient = ExactDecimal(a).divided(by: ExactDecimal(b), digits: 20)
            let error = ExactDecimal(a) - quotient.value * ExactDecimal(b)
            #expect(quotient.isRounded == !error.isZero)
            let unit = ExactDecimal(isNegative: false, limbs: [1], exponent: quotient.value.exponent)
            let twice = error * ExactDecimal(error.isNegative ? -2 : 2)
            #expect(!quotient.isRounded || !(unit * ExactDecimal(positive) < twice))
        }
    }

    @Test func longDivisionLeavesARest() throws {
        var random = SeededGenerator(state: 5)
        // Limbs at the ends of their range are where a guessed digit is wrong.
        func limbs(_ count: Int) -> [UInt32] {
            var limbs = (0..<count).map { _ in
                [0, 1, 499_999_999, 500_000_000, 999_999_998, 999_999_999, UInt32.random(in: 0..<1_000_000_000, using: &random)]
                    .randomElement(using: &random)!
            }
            while limbs.last == 0 { limbs.removeLast() }
            return limbs
        }
        for _ in 0..<20_000 {
            let a = limbs(Int.random(in: 0...8, using: &random)), b = limbs(Int.random(in: 1...5, using: &random))
            guard !b.isEmpty else { continue }
            let (quotient, remainder) = ExactDecimal.division(a, b)
            func number(_ limbs: [UInt32]) -> ExactDecimal { ExactDecimal(isNegative: false, limbs: limbs, exponent: 0) }
            #expect(number(remainder) < number(b))
            #expect((number(quotient) * number(b) + number(remainder)).limbs == a)
            #expect(quotient.last != 0 && remainder.last != 0)
        }
    }

    @Test func rootsAreRoundedOnce() throws {
        var random = SeededGenerator(state: 3)
        for _ in 0..<500 {
            let n = Int.random(in: 1...(1 << Int.random(in: 1...60, using: &random)), using: &random)
            let d = Int.random(in: 1...1_000, using: &random)
            let digits = Int.random(in: 1...40, using: &random)
            let root = ExactDecimal(n).squareRoot(over: ExactDecimal(d), digits: digits)
            // (root ± half a unit)² encloses n / d.
            let exponent = root.value.exponent
            let half = ExactDecimal(5, exponent: exponent - 1)
            let low = root.value - half, high = root.value + half
            #expect(!(ExactDecimal(n) < low * low * ExactDecimal(d)))
            #expect(!(high * high * ExactDecimal(d) < ExactDecimal(n)))
            #expect(root.isRounded == !(root.value * root.value * ExactDecimal(d) - ExactDecimal(n)).isZero)
        }
        #expect(try ExactDecimal(144).squareRoot(over: ExactDecimal(100), digits: 5).value.json(at: "") == .number(try JSONNumber(parsing: "1.2")))
        #expect(try ExactDecimal(2).squareRoot(over: ExactDecimal(1), digits: 20).value.json(at: "") == .number(try JSONNumber(parsing: "1.4142135623730950488")))
    }

    /// Whatever is allocated, all units are, and none is off by a whole one.
    @Test func allocationsAddUp() throws {
        var random = SeededGenerator(state: 4)
        for _ in 0..<200 {
            let values = (0..<Int.random(in: 1...12, using: &random)).map { _ in Int.random(in: 0...500, using: &random) }
            let total = values.reduce(0, +)
            guard total > 0 else { continue }
            let units = Int.random(in: 1...150, using: &random)
            let result = try PivotDefinition(select: ["v"], calculate: [.init("u", .allocate(.units(units)), of: "v")],
                                             expand: .init(by: "u", position: "p", within: []))
                .evaluate(PivotSource(rows: values.map { ["v": .number(JSONNumber(integer: $0))] }))
            #expect(result.rows.indices.map { result[$0, "p"]?.intValue } == Array(0..<units))
            for (row, value) in values.enumerated() {
                let count = result.rows.count { $0.sourceRows == [row] }
                #expect(count == value * units / total || count == value * units / total + 1)
            }
        }
    }

    /// Whatever the grouping, every row is counted once and nothing is lost.
    @Test func groupsPartitionTheRows() throws {
        var random = SeededGenerator(state: 2)
        for _ in 0..<60 {
            let cents = (0..<Int.random(in: 1...200, using: &random)).map { _ in Int.random(in: -9_999...9_999, using: &random) }
            let rows = try cents.map { value -> JSONObject in
                ["a": .number(JSONNumber(integer: value.magnitude % 5)), "b": .string("k\(value.magnitude % 3)"),
                 "amount": try .number(parsing: "\(value)e-2")]
            }
            let source = PivotSource(columns: [.init("amount", isAdditive: true)], rows: rows)
            let sum = PivotDefinition.Measure("t", .sum, of: "amount")
            let count = PivotDefinition.Measure("n", .count)
            let grand = try PivotDefinition(measures: [sum]).evaluate(source)
            #expect(try grand[0, "t"] == .number(parsing: "\(cents.reduce(0, +))e-2"))

            let bins = PivotDefinition.Bins(.width(JSONNumber(integer: 7), origin: JSONNumber(integer: 0)))
            for definition in [
                PivotDefinition(groupBy: ["a", "b"], measures: [sum, count]),
                PivotDefinition(groupBy: ["a", "b"], measures: [sum, count], complete: [.init("a"), .init("b")]),
                PivotDefinition(groupBy: ["a"], measures: [sum, count], top: .init(2, of: "a", by: "t", others: "rest")),
                PivotDefinition(derive: [.init("bin", from: "amount", .bin(bins))], groupBy: ["bin"], measures: [sum, count],
                                complete: [.init("bin")]),
            ] {
                let result = try definition.evaluate(source)
                #expect(result.rows.flatMap(\.sourceRows).sorted() == Array(rows.indices))
                #expect(result.rows.indices.allSatisfy { result[$0, "n"]?.intValue == result.rows[$0].sourceRows.count })
                let total = result.rows.indices.compactMap { result[$0, "t"]?.numberValue }.compactMap(ExactDecimal.init)
                    .reduce(.zero, +)
                #expect(try total.json(at: "") == grand[0, "t"])
                for (index, row) in result.rows.enumerated() where definition.derive.count == 1 {
                    let lower = result[index, "bin.lower"]!.numberValue!, upper = result[index, "bin.upper"]!.numberValue!
                    #expect(row.sourceRows.allSatisfy { rows[$0]["amount"]!.numberValue! >= lower && rows[$0]["amount"]!.numberValue! < upper })
                }
            }
        }
    }

    @Test func cancellationStopsAnEvaluation() async throws {
        let source = PivotSource(rows: Array(repeating: ["a": 1], count: 50_000))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try PivotDefinition(groupBy: ["a"]).evaluate(source)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
