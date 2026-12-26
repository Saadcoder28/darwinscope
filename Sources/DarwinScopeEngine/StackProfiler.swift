import Darwin
import SamplingPolicies

/// One control window of a profiling run: enough to replay a policy offline.
public struct ProfileWindow: Sendable, Hashable, Codable {
    public struct Sample: Sendable, Hashable, Codable {
        public var uptimeNanoseconds: UInt64
        /// Number of the function, for `StackProfiler.functions`.
        public var function: Int
    }

    public var endUptimeNanoseconds: UInt64
    public var durationNanoseconds: UInt64
    /// Samples per second aimed for, after the budget.
    public var rate: Double
    public var samples: [Sample]
    /// Counters of the whole target process over the window.
    public var instructions: UInt64
    public var cycles: UInt64
    /// CPU time of the target. The kernel updates it late, by up to about 11 ms.
    public var targetNanoseconds: UInt64
    /// CPU time of the profiling thread.
    public var profilerNanoseconds: UInt64
    /// Set when the policy decided that the target's behaviour changed.
    public var change: DetectedChange?

    /// Below this, about 1 ms of work, the ratio of the counters is mostly noise.
    private static let minimumCycles: UInt64 = 4_000_000

    /// What a policy gets to see of this window, live and in replay.
    public var forPolicy: PolicyWindow {
        PolicyWindow(
            functions: samples.map(\.function),
            instructionsPerCycle: cycles >= Self.minimumCycles ? Double(instructions) / Double(cycles) : nil
        )
    }
}

/// Samples a target on a schedule that a policy adjusts after every window.
///
/// `run` blocks and takes its timing from the calling thread, so give it a thread of its own and
/// not one from Swift's concurrency pool. Not Sendable.
public final class StackProfiler {
    /// Function names by number. Number 0 stands for samples in no known function of the program.
    public private(set) var functions = ["?"]
    public private(set) var policy: SamplingPolicy
    /// Asked before every window; true ends the run early.
    var isStopped: () -> Bool = { false }
    private var numbers: [String: Int] = [:]
    private var budget: BudgetGuard
    private let target: StackTarget
    private let symbolizer: Symbolizer
    private let candidates: Set<String>?

    /// - Parameters:
    ///   - functions: the functions to tell apart. Time in anything they call counts as theirs.
    ///     Nil for every function in the program.
    ///   - budget: the share of one core that sampling may use, whatever the policy.
    public init(
        _ target: StackTarget, policy: PolicyConfiguration, functions: Set<String>? = nil, budget: Double = 0.05
    ) throws(StackSamplingError) {
        self.target = target
        candidates = functions
        self.policy = SamplingPolicy(policy)
        self.budget = BudgetGuard(limit: budget)
        symbolizer = try target.symbolizer()
    }

    /// Current estimate of each function's share of time.
    public var profile: [String: Double] {
        var shares: [String: Double] = [:]
        for (number, share) in policy.profile { shares[functions[number]] = share }
        return shares
    }

    /// Profiles for the given time and passes on every finished window.
    public func run(for duration: Duration, onWindow: (ProfileWindow) -> Void = { _ in }) throws(StackSamplingError) {
        var start = Clock.uptimeNanoseconds()
        let end = start + UInt64(max(duration, .zero) / .nanoseconds(1))
        let timer = PreciseTimer()
        var counters = try target.counters()
        var cpu = Clock.threadCPUNanoseconds()
        while start < end, !isStopped() {
            let windowEnd = start + SamplingPolicy.windowNanoseconds
            let rate = budget.allowed(policy.rate)
            var samples: [ProfileWindow.Sample] = []
            var next = start + Self.gap(rate)
            while next < windowEnd {
                timer.wait(until: next)
                for sample in try target.capture() {
                    samples.append(.init(uptimeNanoseconds: sample.uptimeNanoseconds, function: number(for: sample)))
                }
                next += Self.gap(rate)
                // When late, draw again from now: samples that were missed are not made up for in a
                // burst. The gaps have no memory, so this adds no pattern.
                let now = Clock.uptimeNanoseconds()
                if next < now { next = now + Self.gap(rate) }
            }
            timer.wait(until: windowEnd)

            let current = try target.counters()
            let instructions = current.instructions &- counters.instructions, cycles = current.cycles &- counters.cycles
            let targetTime = current.cpuNanoseconds &- counters.cpuNanoseconds
            counters = current
            // The times and the change follow once the policy has done its part, which costs time too.
            var window = ProfileWindow(
                endUptimeNanoseconds: 0, durationNanoseconds: 0, rate: rate, samples: samples,
                instructions: instructions, cycles: cycles, targetNanoseconds: targetTime, profilerNanoseconds: 0
            )
            window.change = policy.observe(window.forPolicy)
            let now = Clock.uptimeNanoseconds(), cpuNow = Clock.threadCPUNanoseconds()
            window.endUptimeNanoseconds = now
            window.durationNanoseconds = now - start
            window.profilerNanoseconds = cpuNow - cpu
            budget.add(wallNanoseconds: now - start, cpuNanoseconds: cpuNow - cpu, samples: samples.count)
            onWindow(window)
            cpu = cpuNow
            start = now
        }
    }

    private static func gap(_ rate: Double) -> UInt64 {
        SampleGap.nanoseconds(rate: rate, uniform: .random(in: 0..<1))
    }

    private func number(for sample: StackSample) -> Int {
        guard let name = symbolizer.innermostProgramFunction(of: sample, among: candidates) else { return 0 }
        if let number = numbers[name] { return number }
        functions.append(name)
        numbers[name] = functions.count - 1
        return functions.count - 1
    }
}
