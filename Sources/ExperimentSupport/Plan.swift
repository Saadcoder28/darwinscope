import DarwinScopeEngine
import SamplingPolicies

/// S1 to S4 of docs/research/experiment-methodology.md, section 3.
public enum Workload: String, Sendable, CaseIterable, Codable {
    case s1 = "S1", s2 = "S2", s3 = "S3", s4 = "S4"

    var program: TestProgram { self == .s4 ? .algorithmWorkload : .phaseWorkload }

    func arguments(seed: Int) -> [String] {
        switch self {
        case .s1: ["visible", "\(seed)"]
        case .s2: ["hidden", "\(seed)"]
        case .s3: ["steady", "\(seed)"]
        case .s4: ["\(seed)"]
        }
    }
}

/// Target sample counts found by tuning: workload, then budget, then policy.
public typealias TunedTargets = [String: [String: [String: Int]]]

public struct Condition: Sendable, Hashable, Codable {
    public var workload: Workload
    /// Nil for a run without sampling.
    public var policy: PolicyKind?
    /// Samples per second of the main baseline, which defines the budget. Fixed policies use it as
    /// their rate, and adaptive ones half of it as their minimum.
    public var budget: Double
    /// One of Apple's profilers in place of ours. Then there is no policy.
    public var tool: NativeTool?

    public init(_ workload: Workload, _ policy: PolicyKind?, _ budget: Double) {
        self.workload = workload
        self.policy = policy
        self.budget = budget
    }

    init(_ workload: Workload, _ tool: NativeTool) {
        self.init(workload, nil, 0)
        self.tool = tool
    }

    public var isAdaptive: Bool { policy == .targetStacks || policy == .targetCounters }

    /// - Returns: nil for a run without sampling, and for an adaptive policy without a tuned target.
    public func configuration(_ tuned: TunedTargets) -> PolicyConfiguration? {
        guard let policy else { return nil }
        var configuration = PolicyConfiguration(kind: policy, fixedRate: budget)
        configuration.minimumRate = budget / 2
        if isAdaptive {
            guard let target = tuned[workload.rawValue]?[Self.name(budget)]?[policy.rawValue] else { return nil }
            configuration.targetSamples = target
        }
        return configuration
    }

    public static func name(_ budget: Double) -> String { budget == budget.rounded() ? "\(Int(budget))" : "\(budget)" }
}

public struct PlannedRun: Sendable, Hashable, Codable {
    public var id: String
    public var block: Int
    public var seed: Int
    public var condition: Condition
    public var isRepeat = false

    /// The second attempt after a disturbed run.
    public var repeated: PlannedRun {
        var copy = self
        copy.id += "-repeat"
        copy.isRepeat = true
        return copy
    }
}

/// The stages of section 7, in order. A block holds every condition once, on one seed.
public enum Stage: String, Sendable, CaseIterable {
    /// Tuning: fast traces, on which target sample counts are chosen by replay.
    case trace
    /// Tuning: what the lowest rates cost that are no baseline themselves.
    case floor
    /// Tuning: what the baseline costs at each budget.
    case baseline
    /// Tuning: do the chosen targets cost what the baseline costs?
    case verify
    case pilot, first, second
    /// L1: S4 for an hour, to look for a leak.
    case sustained
    /// Two short blocks to try out the tools, on seeds that no experiment uses.
    case trial
    /// The comparison with Apple's profilers, docs/research/native-tools-plan.md.
    case native
    /// One short recording, to see whether macOS allows it.
    case nativeTrial = "native-trial"

    public var seeds: ClosedRange<Int> {
        switch self {
        case .trace: 5001...5005
        case .floor: 5006...5006
        case .baseline, .verify: 5006...5008
        case .pilot: 6001...6003
        case .first, .second: 1001...1010
        case .sustained: 7001...7001
        case .trial: 9101...9102
        case .native: 1101...1105
        case .nativeTrial: 9201...9201
        }
    }

    public var conditions: [Condition] {
        let middle = 50.0, visible: [Workload] = [.s1, .s4]
        func each(_ workloads: [Workload], _ policies: [PolicyKind], _ budgets: [Double]) -> [Condition] {
            workloads.flatMap { workload in
                policies.flatMap { policy in budgets.map { Condition(workload, policy, $0) } }
            }
        }
        switch self {
        case .trace: return each(Workload.allCases, [.fixedSegments], [1000])
        case .floor: return each(visible, [.fixedSegments], [12.5]) + each([.s2, .s3], [.fixedSegments], [25])
        case .baseline: return each(visible, [.fixedSegments], [25, 50, 100]) + each([.s2, .s3], [.fixedSegments], [middle])
        case .verify: return each(Workload.allCases, [.targetStacks, .targetCounters], [middle])
            + each(visible, [.targetCounters], [25, 100])
        case .pilot: return each(visible, [.fixedSegments, .targetCounters], [middle])
        case .first: return each(Workload.allCases, PolicyKind.allCases, [middle]) + [Condition(.s3, nil, 0)]
        case .second: return each(visible, [.fixedSegments, .targetCounters], [25, 100])
        case .sustained: return [Condition(.s4, .targetCounters, middle)]
        case .trial: return each([.s1, .s4], [.fixedSegments, .targetCounters], [middle]) + [Condition(.s3, nil, 0)]
        case .native: return NativeTool.allCases.map { Condition(.s4, $0) }
            + [Condition(.s4, .fixedSegments, 1000), Condition(.s4, .targetCounters, middle), Condition(.s4, nil, 0)]
        case .nativeTrial: return NativeTool.allCases.map { Condition(.s4, $0) }
        }
    }

    /// Before the measured part. Apple's tools need time to start.
    public var warmUp: Int { self == .native ? 20 : 10 }
    public var measuredSeconds: Int {
        switch self {
        case .sustained: 3600
        case .nativeTrial: 15
        default: 120
        }
    }
    /// After the measured part, so that the workload's log reaches past its end.
    public var tail: Int {
        switch self {
        case .native: 10
        case .nativeTrial: 5
        default: 0
        }
    }
    public var repeatsDisturbedRuns: Bool { self != .sustained && self != .nativeTrial }

    /// Random order within each block, the same every time, so that a stopped session can go on.
    public var runs: [PlannedRun] {
        var random = SplitMix64(state: 20261222)
        return seeds.enumerated().flatMap { index, seed in
            conditions.shuffled(using: &random).enumerated().map { place, condition in
                let policy = condition.policy.map { "\($0.rawValue)-\(Condition.name(condition.budget))" }
                    ?? condition.tool?.rawValue ?? "unsampled"
                let block = index + 1
                return PlannedRun(
                    id: "\(rawValue)-\(padded(block))-\(padded(place + 1))-\(condition.workload.rawValue)-\(policy)",
                    block: block, seed: seed, condition: condition
                )
            }
        }
    }

    private func padded(_ number: Int) -> String { number < 10 ? "0\(number)" : "\(number)" }
}

/// Small and the same on every system, unlike the standard generator.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }
}
