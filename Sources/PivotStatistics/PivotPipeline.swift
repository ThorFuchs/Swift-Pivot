// SPDX-License-Identifier: Apache-2.0
import JSON
import Pivot

/// Definitions that run one after the other, each on the table of the one
/// before, as a value that can be stored and shared.
public struct PivotPipeline: Hashable, Sendable {
    /// One definition of the chain. A later version can add kinds, so a `switch` needs a `default`.
    public enum Step: Hashable, Sendable {
        /// Exact steps.
        case pivot(PivotDefinition)
        /// An estimate.
        case statistics(StatisticsDefinition)
    }

    /// At least one.
    public var steps: [Step]
    /// No step rounds to more significant digits than this. 15 fit into a
    /// `Double` and are what most drawings can take. `nil` leaves it to the steps.
    public var digits: Int?

    /// Creates a pipeline. An evaluation needs at least one step.
    public init(_ steps: [Step], digits: Int? = nil) {
        self.steps = steps
        self.digits = digits
    }
}

/// What a pipeline found, with the way back to its source.
public struct PipelineResult: Hashable, Sendable {
    /// What a step found, before its rows are led back to the source.
    public enum Step: Hashable, Sendable {
        /// The table of exact steps.
        case pivot(PivotResult)
        /// Says with `method` and `groups` what was fitted, such as the bandwidth.
        case statistics(StatisticsResult)

        /// The step's table, of either kind.
        public var table: PivotResult {
            switch self {
            case .pivot(let table): table
            case .statistics(let result): result.table
            }
        }
    }

    /// The last table. Its rows name rows of the pipeline's source.
    public var table: PivotResult
    /// One result per step. The rows of each name rows of the step before.
    public var steps: [Step]
}

extension PivotPipeline {
    /// Evaluates in memory. Checks for task cancellation.
    ///
    /// - Throws: `PivotError`. Its path starts with the step, such as
    ///   `steps[1].pivot.measures[0]`. Its row is one of the source, or `nil`
    ///   if several rows went into the one with the mistake.
    public func evaluate(_ source: PivotSource, limits: PivotLimits = PivotLimits()) throws -> PipelineResult {
        guard let first = steps.first else {
            throw PivotError(.contradiction, at: "steps", "A pipeline needs a step.")
        }
        if let digits, digits < 1 { throw PivotError(.contradiction, at: "digits", "digits has to be at least 1.") }
        var results: [PipelineResult.Step] = []
        var table = try evaluate(first, at: 0, on: source, tracedBy: nil, limits: limits, into: &results)
        for (index, step) in steps.enumerated().dropFirst() {
            table = try evaluate(step, at: index, on: PivotSource(results[index - 1].table), tracedBy: table, limits: limits, into: &results)
        }
        return PipelineResult(table: table, steps: results)
    }

    /// `earlier` is the source of this step with the rows of the pipeline's source.
    private func evaluate(_ step: Step, at index: Int, on source: PivotSource, tracedBy earlier: PivotResult?, limits: PivotLimits,
                          into results: inout [PipelineResult.Step]) throws -> PivotResult {
        do {
            let result: PipelineResult.Step
            switch step {
            case .pivot(var definition):
                definition.digits = min(definition.digits, digits ?? .max)
                result = try .pivot(definition.evaluate(source, limits: limits))
            case .statistics(var definition):
                definition.digits = min(definition.digits, digits ?? .max)
                result = try .statistics(definition.evaluate(source, limits: limits))
            }
            results.append(result)
            return earlier.map(result.table.tracing) ?? result.table
        } catch var error as PivotError {
            error.path = "steps[\(index)].\(step.name).\(error.path)"
            if let earlier, let row = error.row {
                let rows = earlier.rows[row].sourceRows
                error.row = rows.count == 1 ? rows[0] : nil
            }
            throw error
        }
    }
}

// MARK: JSON

extension PivotPipeline {
    /// The version of the JSON form that this module reads and writes.
    public static let version = 1

    /// Reads the JSON form: `{"version": 1, "steps": [{"pivot": {…}}, {"statistics": {…}}]}`.
    ///
    /// The definitions may leave out their own version, it is the same.
    public init(json: JSON) throws {
        let root = try Members(json, at: "")
        guard try root.required("version").numberValue == JSONNumber(integer: Self.version) else {
            throw PivotError(.malformedDefinition, at: "version", "Only version \(Self.version) is supported.")
        }
        _ = try root.required("steps")
        steps = try root.list("steps", Step.init)
        guard !steps.isEmpty else { throw root.malformed("steps", "A pipeline needs a step.") }
        digits = try root.integer("digits")
        try root.finish()
    }

    /// The JSON form. Reading it gives an equal pipeline.
    public var json: JSON {
        var members = [("version", JSON.number(JSONNumber(integer: Self.version)))]
        if let digits { members.append(("digits", .number(JSONNumber(integer: digits)))) }
        members.append(("steps", .array(steps.map(\.json))))
        return .members(members)
    }
}

extension PivotPipeline.Step {
    fileprivate var name: String {
        switch self {
        case .pivot: "pivot"
        case .statistics: "statistics"
        }
    }

    fileprivate init(json: JSON, at path: String) throws {
        guard let object = json.objectValue, object.count == 1, let member = object.first(where: { _ in true }) else {
            throw PivotError(.malformedDefinition, at: path, "Expected an object with one member, pivot or statistics.")
        }
        let name = member.key.string
        do {
            switch name {
            case "pivot": self = try .pivot(PivotDefinition(json: Self.versioned(member.value)))
            case "statistics": self = try .statistics(StatisticsDefinition(json: Self.versioned(member.value)))
            default: throw PivotError(.malformedDefinition, at: "", "There is no step \(name), only pivot and statistics.")
            }
        } catch var error as PivotError {
            error.path = [path, name, error.path].filter { !$0.isEmpty }.joined(separator: ".")
            throw error
        }
    }

    /// A definition with the pipeline's version, if it names none.
    private static func versioned(_ json: JSON) throws -> JSON {
        guard let object = json.objectValue, object["version"] == nil else { return json }
        return try .object(JSONObject(members: [JSONMember("version", value: .number(JSONNumber(integer: PivotPipeline.version)))] + Array(object)))
    }

    fileprivate var json: JSON {
        let definition = switch self {
        case .pivot(let definition): definition.json
        case .statistics(let definition): definition.json
        }
        let members = definition.objectValue!.filter { $0.key.string != "version" }.map { ($0.key.string, $0.value) }
        return .members([(name, .members(members))])
    }
}
