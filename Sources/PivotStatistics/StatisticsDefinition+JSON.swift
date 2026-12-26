// SPDX-License-Identifier: Apache-2.0
import JSON
import Pivot

extension StatisticsDefinition {
    /// The version of the JSON form that this module reads and writes.
    public static let version = 1

    /// Reads the JSON form. Unknown members and versions are errors.
    public init(json: JSON) throws {
        let root = try Members(json, at: "")
        guard try root.required("version").numberValue == JSONNumber(integer: Self.version) else {
            throw PivotError(.malformedDefinition, at: "version", "Only version \(Self.version) is supported.")
        }
        let op = try root.name("op")
        let operation: Operation
        switch op {
        case "density" where root.object["y"] != nil: operation = try .jointDensity(JointDensity(root))
        case "density": operation = try .density(Density(root))
        case "interval": operation = try .interval(Interval(root))
        case "regression": operation = try .regression(Regression(root))
        case "loess": operation = try .loess(Loess(root))
        case "histogram": operation = try .histogram(Histogram(root))
        case "roc": operation = try .roc(ReceiverOperatingCharacteristic(root))
        case "quantile": operation = try .quantile(QuantilePairs(root))
        case "correlation": operation = try .correlation(Correlation(root))
        case "sampling": operation = try .sampling(Sampling(root))
        default: throw root.unknown(op, for: "op")
        }
        try self.init(operation, within: root.names("within"), output: root.list("output", PivotDefinition.Output.init),
                      digits: root.integer("digits") ?? Self.defaultDigits)
        try root.finish()
    }

    /// The JSON form. Reading it gives an equal definition.
    public var json: JSON {
        var members: [(String, JSON)] = [("version", .integer(Self.version))]
        let step: [(String, JSON)] = switch operation {
        case .density(let density): [("op", "density")] + density.members
        case .jointDensity(let density): [("op", "density")] + density.members
        case .interval(let interval): [("op", "interval")] + interval.members
        case .regression(let regression): [("op", "regression")] + regression.members
        case .loess(let loess): [("op", "loess")] + loess.members
        case .histogram(let histogram): [("op", "histogram")] + histogram.members
        case .roc(let roc): [("op", "roc")] + roc.members
        case .quantile(let pairs): [("op", "quantile")] + pairs.members
        case .correlation(let correlation): [("op", "correlation")] + correlation.members
        case .sampling(let sampling): [("op", "sampling")] + sampling.members
        }
        members += step
        if !within.isEmpty { members.append(("within", .array(within.map { .string($0) }))) }
        if !output.isEmpty { members.append(("output", .array(output.map(\.json)))) }
        if digits != Self.defaultDigits { members.append(("digits", .integer(digits))) }
        return .members(members)
    }
}

extension JSON {
    fileprivate static func integer(_ value: some BinaryInteger) -> JSON { .number(JSONNumber(integer: value)) }
}

extension Members {
    fileprivate func optionalNumber(_ name: String) throws -> JSONNumber? { try optional(name) == nil ? nil : number(name) }

    fileprivate func requiredInteger(_ name: String) throws -> Int {
        _ = try required(name)
        return try integer(name)!
    }

    fileprivate func seed() throws -> UInt64 {
        guard let seed = try? number("seed").integer(as: UInt64.self) else {
            throw malformed("seed", "Expected an integer from 0 to 2^64 − 1.")
        }
        return seed
    }

    fileprivate func numbers(_ name: String) throws -> [JSONNumber] {
        try array(name).enumerated().map { index, item in
            guard let number = item.numberValue else { throw malformed("\(name)[\(index)]", "Expected a number.") }
            return number
        }
    }
}

extension StatisticsDefinition.Density {
    fileprivate init(_ members: Members) throws {
        let bandwidth: Bandwidth
        if let number = try members.required("bandwidth").numberValue {
            bandwidth = .fixed(number)
        } else {
            switch try members.name("bandwidth") {
            case "silverman": bandwidth = .silverman
            case "scott": bandwidth = .scott
            case let other: throw members.unknown(other, for: "bandwidth")
            }
        }
        if let reference = try members.optionalName("reference"), reference != "normal" {
            throw members.unknown(reference, for: "reference")
        }
        try self.init(of: members.name("column"), weight: members.optionalName("weight"), bandwidth: bandwidth,
                      points: members.integer("points") ?? 128, from: members.optionalNumber("from"), to: members.optionalNumber("to"),
                      comparesWithNormal: members.optional("reference") != nil)
    }

    fileprivate var members: [(String, JSON)] {
        var members: [(String, JSON)] = [("column", .string(column))]
        if let weight { members.append(("weight", .string(weight))) }
        let width: JSON = switch bandwidth {
        case .fixed(let number): .number(number)
        case .silverman: "silverman"
        case .scott: "scott"
        }
        members += [("bandwidth", width), ("points", .integer(points))]
        if let from { members.append(("from", .number(from))) }
        if let to { members.append(("to", .number(to))) }
        if comparesWithNormal { members.append(("reference", "normal")) }
        return members
    }
}

extension StatisticsDefinition.JointDensity {
    fileprivate init(_ members: Members) throws {
        let bandwidth: Bandwidth
        if let object = members.optional("bandwidth"), object.objectValue != nil {
            let widths = try Members(object, at: "bandwidth")
            bandwidth = try .fixed(x: widths.number("x"), y: widths.number("y"))
            try widths.finish()
        } else {
            let rule = try members.name("bandwidth")
            guard rule == "scott" else { throw members.unknown(rule, for: "bandwidth") }
            bandwidth = .scott
        }
        try self.init(x: members.name("x"), y: members.name("y"), weight: members.optionalName("weight"), bandwidth: bandwidth,
                      points: members.integer("points") ?? 64)
    }

    fileprivate var members: [(String, JSON)] {
        var members: [(String, JSON)] = [("x", .string(x)), ("y", .string(y))]
        if let weight { members.append(("weight", .string(weight))) }
        let width: JSON = switch bandwidth {
        case .fixed(let x, let y): .members([("x", .number(x)), ("y", .number(y))])
        case .scott: "scott"
        }
        return members + [("bandwidth", width), ("points", .integer(points))]
    }
}

extension StatisticsDefinition.Interval {
    fileprivate init(_ members: Members) throws {
        let name = try members.name("method")
        let method: Method
        switch name {
        case "mean-t": method = .meanT
        case "prediction-t": method = .predictionT
        case "mean-bootstrap": method = try .meanBootstrap(resamples: members.requiredInteger("resamples"), seed: members.seed())
        case "median-bootstrap": method = try .medianBootstrap(resamples: members.requiredInteger("resamples"), seed: members.seed())
        case "proportion-wilson": method = .proportionWilson
        default: throw members.unknown(name, for: "method")
        }
        try self.init(of: members.name("column"), method, level: members.number("level"))
    }

    fileprivate var members: [(String, JSON)] {
        func bootstrap(_ name: JSON, _ resamples: Int, _ seed: UInt64) -> [(String, JSON)] {
            [("method", name), ("resamples", .integer(resamples)), ("seed", .integer(seed))]
        }
        let method: [(String, JSON)] = switch method {
        case .meanT: [("method", "mean-t")]
        case .predictionT: [("method", "prediction-t")]
        case .meanBootstrap(let resamples, let seed): bootstrap("mean-bootstrap", resamples, seed)
        case .medianBootstrap(let resamples, let seed): bootstrap("median-bootstrap", resamples, seed)
        case .proportionWilson: [("method", "proportion-wilson")]
        }
        return [("column", .string(column))] + method + [("level", .number(level))]
    }
}

extension StatisticsDefinition.Regression.Places {
    fileprivate init(_ members: Members) throws {
        self = if members.optional("at") != nil { try .at(members.numbers("at")) } else {
            try .points(members.integer("points") ?? 50)
        }
    }

    fileprivate var member: (String, JSON) {
        switch self {
        case .points(let count): ("points", .integer(count))
        case .at(let values): ("at", .array(values.map { .number($0) }))
        }
    }
}

extension StatisticsDefinition.Regression {
    fileprivate init(_ members: Members) throws {
        let places = try Places(members), degree = try members.integer("degree") ?? 1
        let (x, y) = try (members.name("x"), members.name("y"))
        if let band: Band = try members.choice("band") {
            try self.init(x: x, y: y, degree: degree, places: places, band: band, level: members.number("level"))
        } else {
            self.init(x: x, y: y, degree: degree, places: places)
        }
    }

    fileprivate var members: [(String, JSON)] {
        var members: [(String, JSON)] = [("x", .string(x)), ("y", .string(y))]
        if degree != 1 { members.append(("degree", .integer(degree))) }
        members.append(places.member)
        if let band { members.append(("band", .string(band.rawValue))) }
        if let level { members.append(("level", .number(level))) }
        return members
    }
}

extension StatisticsDefinition.Loess {
    fileprivate init(_ members: Members) throws {
        try self.init(x: members.name("x"), y: members.name("y"), span: members.number("span"),
                      iterations: members.integer("iterations") ?? 3, places: .init(members))
    }

    fileprivate var members: [(String, JSON)] {
        [("x", .string(x)), ("y", .string(y)), ("span", .number(span)), ("iterations", .integer(iterations)), places.member]
    }
}

extension StatisticsDefinition.Histogram {
    fileprivate init(_ members: Members) throws {
        let bins: Bins
        if try members.required("bins").numberValue != nil {
            bins = try .count(members.requiredInteger("bins"))
        } else {
            switch try members.name("bins") {
            case "sturges": bins = .sturges
            case "scott": bins = .scott
            case "freedman-diaconis": bins = .freedmanDiaconis
            case let other: throw members.unknown(other, for: "bins")
            }
        }
        try self.init(of: members.name("column"), bins: bins, closure: members.choice("closure") ?? .leftClosed)
    }

    fileprivate var members: [(String, JSON)] {
        let bins: JSON = switch bins {
        case .count(let count): .integer(count)
        case .sturges: "sturges"
        case .scott: "scott"
        case .freedmanDiaconis: "freedman-diaconis"
        }
        return [("column", .string(column)), ("bins", bins), ("closure", .string(closure.rawValue))]
    }
}

extension StatisticsDefinition.ReceiverOperatingCharacteristic {
    fileprivate init(_ members: Members) throws {
        try self.init(score: members.name("score"), label: members.name("label"), positive: members.required("positive"))
    }

    fileprivate var members: [(String, JSON)] {
        [("score", .string(score)), ("label", .string(label)), ("positive", positive)]
    }
}

extension StatisticsDefinition.QuantilePairs {
    fileprivate init(_ members: Members) throws {
        let against = try members.required("against")
        let reference: Reference
        if against.objectValue != nil {
            let object = try Members(against, at: "against")
            reference = if let group = object.optional("group") { .group(group) } else { try .column(object.name("column")) }
            try object.finish()
        } else {
            let name = try members.name("against")
            guard name == "normal" else { throw members.unknown(name, for: "against") }
            reference = .normal
        }
        let probabilities: Probabilities = if members.optional("probabilities") != nil {
            try .values(members.numbers("probabilities"))
        } else {
            try .points(members.requiredInteger("points"))
        }
        try self.init(of: members.name("column"), against: reference, probabilities: probabilities, method: members.requiredChoice("method"))
    }

    fileprivate var members: [(String, JSON)] {
        let against: JSON = switch reference {
        case .normal: "normal"
        case .column(let name): .members([("column", .string(name))])
        case .group(let value): .members([("group", value)])
        }
        let places: (String, JSON) = switch probabilities {
        case .points(let count): ("points", .integer(count))
        case .values(let values): ("probabilities", .array(values.map { .number($0) }))
        }
        return [("column", .string(column)), ("against", against), places, ("method", .string(method.rawValue))]
    }
}

extension StatisticsDefinition.Correlation {
    fileprivate init(_ members: Members) throws {
        _ = try members.required("columns")
        try self.init(of: members.names("columns"), method: members.requiredChoice("method"), missing: members.requiredChoice("missing"))
    }

    fileprivate var members: [(String, JSON)] {
        [("columns", .array(columns.map { .string($0) })), ("method", .string(method.rawValue)), ("missing", .string(missing.rawValue))]
    }
}

extension StatisticsDefinition.Sampling {
    fileprivate init(_ members: Members) throws {
        try self.init(of: members.name("column"), members.requiredChoice("method"), frames: members.requiredInteger("frames"),
                      size: members.integer("size"), seed: members.seed())
    }

    fileprivate var members: [(String, JSON)] {
        var members: [(String, JSON)] = [
            ("column", .string(column)), ("method", .string(method.rawValue)), ("frames", .integer(frames)),
        ]
        if let size { members.append(("size", .integer(size))) }
        return members + [("seed", .integer(seed))]
    }
}
