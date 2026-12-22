import DarwinScopeEngine
import Foundation
import SamplingPolicies

/// Chooses target sample counts so that the adaptive policies cost what the baseline costs, from
/// cost alone. Section 7 of docs/research/experiment-methodology.md.
public struct Tuning {
    public struct Choice: Sendable, Hashable {
        public var condition: Condition
        public var baselineShare: Double
        /// Nil when no count reaches the baseline's cost.
        public var targetSamples: Int?
        /// Live cost of the previous choice, if it was checked.
        public var checkedShare: Double?
        public var checkedSamples: Int?

        /// How far the checked choice was from the baseline: 0.05 for 5% above.
        public var mismatch: Double? { checkedShare.map { $0 / baselineShare - 1 } }
    }

    private var traces: [Workload: [[ProfileWindow]]] = [:]
    /// Mean profiler CPU of fixed rates over all seeds.
    private var fixed: [Condition: Double] = [:]
    private var checks: [Condition: (share: Double, samples: Int)] = [:]

    /// - Parameters:
    ///   - data: the directory that holds one directory per stage.
    ///   - round: the check to correct for, or 0 for the first choice.
    public init(_ data: URL, round: Int) throws {
        for (_, windows) in try Self.runs(data.appending(path: Stage.trace.rawValue)) {
            traces[windows.0.run.condition.workload, default: []].append(windows.1)
        }
        for stage in [Stage.trace, .floor, .baseline] {
            for (condition, records) in try Self.records(data.appending(path: stage.rawValue)) {
                fixed[condition] = Self.mean(records.compactMap(\.profilerShare))
            }
        }
        if round > 0 {
            for (condition, records) in try Self.records(data.appending(path: "\(Stage.verify.rawValue)-\(round)")) {
                guard let samples = records.first?.configuration?.targetSamples else { continue }
                checks[condition] = (Self.mean(records.compactMap(\.profilerShare)), samples)
            }
        }
    }

    init(traces: [Workload: [[ProfileWindow]]], fixed: [Condition: Double]) {
        self.traces = traces
        self.fixed = fixed
    }

    public func choose(_ condition: Condition) -> Choice? {
        guard condition.isAdaptive, let policy = condition.policy, let traces = traces[condition.workload],
              let baseline = fixed[Condition(condition.workload, .fixedSegments, condition.budget)],
              let slow = fixed[Condition(condition.workload, .fixedSegments, condition.budget / 2)],
              let fast = fixed[Condition(condition.workload, .fixedSegments, 1000)]
        else { return nil }
        var configuration = PolicyConfiguration(kind: policy)
        configuration.minimumRate = condition.budget / 2
        let check = checks[condition]
        // An adaptive policy only ever uses its lowest and its highest rate, so its cost is a mix
        // of what those two cost.
        var correction = 1.0
        if let check {
            configuration.targetSamples = check.samples
            let predicted = slow + Replay.meanFastShare(traces, configuration) * (fast - slow)
            correction = check.share / predicted
        }
        let share = (baseline / correction - slow) / (fast - slow)
        return Choice(
            condition: condition, baselineShare: baseline,
            targetSamples: share > 0 ? Replay.target(traces, configuration, share: share) : nil,
            checkedShare: check?.share, checkedSamples: check?.samples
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
