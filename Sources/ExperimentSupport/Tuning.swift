import DarwinScopeEngine
import Foundation
import SamplingPolicies

/// Chooses target sample counts so that the adaptive policies cost what the baseline costs, from
/// cost alone. Section 7 of docs/research/experiment-methodology.md.
public struct Tuning {
    /// Live checks allowed before the closest value has to do.
    public static let rounds = 3
    /// How close to the baseline's cost is close enough.
    static let tolerance = 0.05

    /// What a target sample count cost in live runs.
    public struct Check: Sendable, Hashable {
        public var samples: Int
        public var share: Double
        /// Difference from the baseline: 0.05 for 5% above.
        public var mismatch: Double
    }

    public struct Choice: Sendable, Hashable {
        public var condition: Condition
        public var baselineShare: Double
        /// By round. A round that did not have to check this condition is left out.
        public var checks: [Check]
        /// Nil when no count reaches the baseline's cost.
        public var targetSamples: Int?
    }

    private var traces: [Workload: [[ProfileWindow]]] = [:]
    /// Mean profiler CPU of fixed rates over all seeds.
    private var fixed: [Condition: Double] = [:]
    private var checks: [Condition: [(samples: Int, share: Double)]] = [:]
    private let round: Int

    /// - Parameters:
    ///   - data: the directory that holds one directory per stage.
    ///   - round: the last round of checks to take into account, or 0 for the first choice.
    public init(_ data: URL, round: Int) throws {
        self.round = round
        for (_, windows) in try Self.runs(data.appending(path: Stage.trace.rawValue)) {
            traces[windows.0.run.condition.workload, default: []].append(windows.1)
        }
        for stage in [Stage.trace, .floor, .baseline] {
            for (condition, records) in try Self.records(data.appending(path: stage.rawValue)) {
                fixed[condition] = Self.mean(records.compactMap(\.profilerShare))
            }
        }
        checks = try Self.checks(data, rounds: round)
    }

    init(
        traces: [Workload: [[ProfileWindow]]], fixed: [Condition: Double],
        checks: [Condition: [(samples: Int, share: Double)]] = [:]
    ) {
        self.traces = traces
        self.fixed = fixed
        self.checks = checks
        round = 0
    }

    /// The counts that earlier rounds have checked live, so that they need not be checked again.
    public static func checkedSamples(_ data: URL, before round: Int) throws -> [Condition: Set<Int>] {
        try checks(data, rounds: round - 1).mapValues { Set($0.map(\.samples)) }
    }

    private static func checks(_ data: URL, rounds: Int) throws -> [Condition: [(samples: Int, share: Double)]] {
        var checks: [Condition: [(samples: Int, share: Double)]] = [:]
        for round in 1..<max(rounds, 0) + 1 {
            for (condition, records) in try records(data.appending(path: "\(Stage.verify.rawValue)-\(round)")) {
                guard let samples = records.first?.configuration?.targetSamples else { continue }
                checks[condition, default: []].append((samples, mean(records.compactMap(\.profilerShare))))
            }
        }
        return checks
    }

    public func choose(_ condition: Condition) -> Choice? {
        guard condition.isAdaptive, let policy = condition.policy, let traces = traces[condition.workload],
              let baseline = fixed[Condition(condition.workload, .fixedSegments, condition.budget)],
              let slow = fixed[Condition(condition.workload, .fixedSegments, condition.budget / 2)],
              let fast = fixed[Condition(condition.workload, .fixedSegments, 1000)]
        else { return nil }
        var configuration = PolicyConfiguration(kind: policy)
        configuration.minimumRate = condition.budget / 2
        let checks = (checks[condition] ?? []).map {
            Check(samples: $0.samples, share: $0.share, mismatch: $0.share / baseline - 1)
        }
        // Keep the closest value that was really checked once it is close enough, or once there are
        // no more rounds. A new one would go into the experiment without a check.
        if let closest = checks.min(by: { abs($0.mismatch) < abs($1.mismatch) }),
           abs(closest.mismatch) <= Self.tolerance || round >= Self.rounds {
            return Choice(condition: condition, baselineShare: baseline, checks: checks, targetSamples: closest.samples)
        }
        // An adaptive policy only ever uses its lowest and its highest rate, so its cost is a mix
        // of what those two cost.
        var correction = 1.0
        if let check = checks.last {
            configuration.targetSamples = check.samples
            let predicted = slow + Replay.meanFastShare(traces, configuration) * (fast - slow)
            correction = check.share / predicted
        }
        let share = (baseline / correction - slow) / (fast - slow)
        return Choice(
            condition: condition, baselineShare: baseline, checks: checks,
            targetSamples: share > 0 ? Replay.target(traces, configuration, share: share) : nil
        )
    }

    private static func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(max(values.count, 1)) }

    /// The attempt that counts for every planned run: the repeat, if there was one.
    private static func attempts(_ directory: URL) throws -> [RunRecord] {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
        let ids = Set(names.filter { $0.hasSuffix(".json") && !$0.hasPrefix("session") }.map { String($0.dropLast(5)) })
        return try ids.filter { !ids.contains($0 + "-repeat") }.sorted().map { try RunFiles(directory, $0).readRecord() }
    }

    private static func records(_ directory: URL) throws -> [Condition: [RunRecord]] {
        Dictionary(grouping: try attempts(directory), by: \.run.condition)
    }

    private static func runs(_ directory: URL) throws -> [String: (RunRecord, [ProfileWindow])] {
        var runs: [String: (RunRecord, [ProfileWindow])] = [:]
        for record in try attempts(directory) {
            runs[record.run.id] = (record, try RunFiles(directory, record.run.id).readWindows())
        }
        return runs
    }
}
