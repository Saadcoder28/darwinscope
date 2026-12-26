import DarwinScopeTelemetry
import SamplingPolicies

/// Adds up the windows of a profiling run. Memory use depends on the number of functions only.
struct ProfileSummary {
    private let policy: PolicyKind
    private var samples: [Int: Int] = [:]
    /// The policy's estimate at the end of each window, times the length of the window.
    private var weights: [Int: Double] = [:]
    private var current: [Int: Double] = [:]
    private(set) var wallNanoseconds: UInt64 = 0
    private var profilerNanoseconds: UInt64 = 0, programNanoseconds: UInt64 = 0
    private var changes = 0

    init(_ policy: PolicyKind) { self.policy = policy }

    /// - Parameter estimate: the policy's profile after this window.
    mutating func add(_ window: ProfileWindow, estimate: [Int: Double]) {
        for sample in window.samples { samples[sample.function, default: 0] += 1 }
        for (function, share) in estimate { weights[function, default: 0] += share * Double(window.durationNanoseconds) }
        current = estimate
        wallNanoseconds += window.durationNanoseconds
        profilerNanoseconds += window.profilerNanoseconds
        programNanoseconds += window.targetNanoseconds
        if window.change != nil { changes += 1 }
    }

    /// - Parameter name: the name of a function number, nil if unknown.
    func report(
        program: String, method: SamplingMethod, ending: ProfileReport.Ending?, name: (Int) -> String?
    ) -> ProfileReport {
        // At a fixed rate every moment has the same chance of a sample, so counting is best. An
        // adaptive policy samples most just after a change, and counts would overweight that time.
        let isAdaptive = policy == .targetCounters || policy == .targetStacks
        let amounts = isAdaptive ? weights : samples.mapValues(Double.init)
        let total = amounts.values.reduce(0, +), wall = Double(max(wallNanoseconds, 1))
        let functions = amounts.map { number, amount in
            ProfileReport.Function(
                name: name(number), share: amount / total, currentShare: current[number] ?? 0, samples: samples[number] ?? 0
            )
        }
        return ProfileReport(
            program: program, method: method, seconds: Double(wallNanoseconds) / 1e9,
            functions: functions.sorted { ($0.share, $1.name ?? "") > ($1.share, $0.name ?? "") },
            sampleCount: samples.values.reduce(0, +), changeCount: changes,
            profilerShare: Double(profilerNanoseconds) / wall, programCores: Double(programNanoseconds) / wall, ending: ending
        )
    }
}
