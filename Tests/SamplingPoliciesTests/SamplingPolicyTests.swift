import Testing
@testable import SamplingPolicies

/// Deterministic, so that a failure can be repeated.
private struct Generator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 { // SplitMix64
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }
}

/// Runs a policy against a program whose profile is `shares`, and returns the changes it reported.
private func run(
    _ policy: inout SamplingPolicy, windows: Int, shares: [Double], ipc: Double?, using generator: inout Generator
) -> [DetectedChange] {
    (0..<windows).compactMap { _ in
        let functions = (0..<Int((policy.rate * 0.05).rounded())).map { _ in
            var remaining = Double.random(in: 0..<1, using: &generator)
            return shares.firstIndex { remaining -= $0; return remaining < 0 } ?? shares.count - 1
        }
        return policy.observe(PolicyWindow(functions: functions, instructionsPerCycle: ipc))
    }
}

@Suite struct SamplingPolicyTests {
    private var generator = Generator(state: 1)

    @Test(arguments: [PolicyKind.targetStacks, .targetCounters])
    mutating func slowsDownOnceThereAreEnoughSamples(kind: PolicyKind) {
        var policy = SamplingPolicy(PolicyConfiguration(kind: kind, targetSamples: 200))
        #expect(policy.rate == 1000)
        _ = run(&policy, windows: 3, shares: [0.5, 0.5], ipc: 2, using: &generator)
        #expect(policy.rate == 1000)
        _ = run(&policy, windows: 1, shares: [0.5, 0.5], ipc: 2, using: &generator)
        #expect(policy.rate == 10)
    }

    @Test func fixedRatesStayWithinTheLimits() {
        #expect(SamplingPolicy(PolicyConfiguration(kind: .fixedWindow, fixedRate: 97)).rate == 97)
        #expect(SamplingPolicy(PolicyConfiguration(kind: .fixedSegments, fixedRate: 1e6)).rate == 1000)
        #expect(SamplingPolicy(PolicyConfiguration(kind: .fixedSegments, fixedRate: 0)).rate == 10)
    }

    @Test mutating func aCounterChangeRestartsTheProfile() {
        var policy = SamplingPolicy(PolicyConfiguration(kind: .targetCounters))
        #expect(run(&policy, windows: 40, shares: [1, 0], ipc: 2, using: &generator).isEmpty)
        #expect(policy.rate == 10)
        #expect(policy.observe(PolicyWindow(functions: [1], instructionsPerCycle: 3)) == .counters)
        #expect(policy.rate == 1000)
        #expect(policy.profile == [1: 1])
    }

    @Test mutating func onlySomePoliciesUseCounters() {
        for (kind, expected) in [(PolicyKind.fixedWindow, nil), (.fixedSegments, DetectedChange.counters), (.targetStacks, nil)] {
            var policy = SamplingPolicy(PolicyConfiguration(kind: kind))
            _ = run(&policy, windows: 10, shares: [1, 0], ipc: 2, using: &generator)
            #expect(policy.observe(PolicyWindow(functions: [], instructionsPerCycle: 3)) == expected, "\(kind)")
        }
    }

    @Test func slowCounterDriftAndMissingCountersAreNotChanges() {
        var policy = SamplingPolicy(PolicyConfiguration(kind: .targetCounters))
        var ipc = 1.0
        for _ in 0..<200 {
            #expect(policy.observe(PolicyWindow(functions: [], instructionsPerCycle: ipc)) == nil)
            #expect(policy.observe(PolicyWindow(functions: [], instructionsPerCycle: nil)) == nil)
            ipc *= 1.01
        }
    }

    @Test mutating func theStackTestFindsAChangeThatCountersMiss() {
        var policy = SamplingPolicy(PolicyConfiguration(kind: .targetCounters))
        _ = run(&policy, windows: 60, shares: [0.9, 0.1], ipc: 2, using: &generator)
        // Ten samples a second at this point, so give it a few seconds.
        let changes = run(&policy, windows: 100, shares: [0, 0.1, 0.9], ipc: 2, using: &generator)
        #expect(changes.first == .stacks)
        #expect((policy.profile[2] ?? 0) > 0.7)
    }

    @Test(arguments: PolicyKind.allCases)
    mutating func aSteadyProgramRaisesFewFalseAlarms(kind: PolicyKind) {
        var policy = SamplingPolicy(PolicyConfiguration(kind: kind))
        let shares = [0.4, 0.3, 0.2, 0.1]
        // Ten simulated minutes.
        let changes = run(&policy, windows: 12_000, shares: shares, ipc: 2, using: &generator)
        #expect(changes.count <= 6)
        let error = shares.enumerated().reduce(0) { $0 + abs((policy.profile[$1.offset] ?? 0) - $1.element) }
        #expect(error < 0.35)
    }

    @Test func theWindowPolicyForgetsAfterASecond() {
        var policy = SamplingPolicy(PolicyConfiguration(kind: .fixedWindow))
        #expect(policy.profile.isEmpty)
        _ = policy.observe(PolicyWindow(functions: [1, 1, 2, 2], instructionsPerCycle: nil))
        #expect(policy.profile == [1: 0.5, 2: 0.5])
        for _ in 0..<20 { _ = policy.observe(PolicyWindow(functions: [3], instructionsPerCycle: nil)) }
        #expect(policy.profile == [3: 1])
    }
}

@Suite struct ScheduleTests {
    @Test func gapsAverageToTheRate() {
        var generator = Generator(state: 2)
        let gaps = (0..<20_000).map { _ in
            Double(SampleGap.nanoseconds(rate: 200, uniform: .random(in: 0..<1, using: &generator)))
        }
        let mean = gaps.reduce(0, +) / Double(gaps.count)
        #expect(abs(mean / 5_000_000 - 1) < 0.03)
        // For an exponential distribution the standard deviation equals the mean.
        let deviation = (gaps.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(gaps.count)).squareRoot()
        #expect(abs(deviation / mean - 1) < 0.05)
    }

    @Test func theBudgetLeavesCheapSamplingAlone() {
        var budget = BudgetGuard(limit: 0.02)
        #expect(budget.allowed(1000) == 1000)
        for _ in 0..<100 { budget.add(wallNanoseconds: 50_000_000, cpuNanoseconds: 500_000, samples: 50) }
        #expect(budget.allowed(1000) == 1000)
    }

    @Test func theBudgetHoldsWhenSamplesAreExpensive() {
        // 100 us per sample: a policy that wants 1000 a second would use a tenth of a core.
        var budget = BudgetGuard(limit: 0.02)
        var cpu = 0.0, wall = 0.0
        for window in 0..<2_000 {
            let samples = Int((budget.allowed(1000) * 0.05).rounded())
            budget.add(wallNanoseconds: 50_000_000, cpuNanoseconds: UInt64(samples) * 100_000, samples: samples)
            if window >= 400 { cpu += Double(samples) * 100_000; wall += 50_000_000 }
        }
        #expect(cpu / wall < 0.022)
        #expect(cpu / wall > 0.012, "and it still uses most of what is allowed")
    }

    @Test func theBudgetRecoversOnceSamplesAreCheapAgain() {
        var budget = BudgetGuard(limit: 0.02)
        for _ in 0..<200 { budget.add(wallNanoseconds: 50_000_000, cpuNanoseconds: 5_000_000, samples: 50) }
        #expect(budget.allowed(1000) < 200)
        for _ in 0..<200 { budget.add(wallNanoseconds: 50_000_000, cpuNanoseconds: 1_000, samples: 1) }
        #expect(budget.allowed(1000) == 1000)
    }
}
