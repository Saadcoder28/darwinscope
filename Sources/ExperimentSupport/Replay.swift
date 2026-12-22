import DarwinScopeEngine
import Foundation
import SamplingPolicies

/// Runs the real policy code on recorded windows.
public enum Replay {
    /// The profile a policy reported at the end of each window, by function number, and whether the
    /// replay detected the same changes as the live run. It must: the policies are pure functions.
    static func estimates(
        _ windows: [ProfileWindow], _ configuration: PolicyConfiguration, functions: Int
    ) -> (shares: [[Double]], matches: Bool) {
        var policy = SamplingPolicy(configuration), matches = true
        let shares = windows.map { window in
            if policy.observe(window.forPolicy) != window.change { matches = false }
            let profile = policy.profile
            // Five digits keep the files small and are far below the sampling noise.
            return (0..<functions).map { ((profile[$0] ?? 0) * 1e5).rounded() / 1e5 }
        }
        return (shares, matches)
    }

    /// The share of time an adaptive policy would spend at its maximum rate, on a trace recorded at
    /// that rate. For slow windows the trace is thinned out at random.
    static func fastShare(
        _ trace: [ProfileWindow], _ configuration: PolicyConfiguration, random: inout some RandomNumberGenerator
    ) -> Double {
        let time = Double(trace.reduce(0) { $0 + $1.durationNanoseconds }) / 1e9
        let reached = Double(trace.reduce(0) { $0 + $1.samples.count }) / time
        let kept = min(configuration.minimumRate / reached, 1)
        var policy = SamplingPolicy(configuration), fast = 0
        for window in trace {
            let isFast = policy.rate > configuration.minimumRate
            if isFast { fast += 1 }
            var seen = window
            if !isFast { seen.samples = window.samples.filter { _ in Double.random(in: 0..<1, using: &random) < kept } }
            _ = policy.observe(seen.forPolicy)
        }
        return Double(fast) / Double(max(trace.count, 1))
    }

    /// The mean over several traces and several ways to thin them.
    static func meanFastShare(_ traces: [[ProfileWindow]], _ configuration: PolicyConfiguration) -> Double {
        var random = SplitMix64(state: 1)
        let shares = traces.flatMap { trace in (0..<3).map { _ in fastShare(trace, configuration, random: &random) } }
        return shares.reduce(0, +) / Double(max(shares.count, 1))
    }

    /// The target sample count that spends the given share of time at the maximum rate, or nil if
    /// even a very large one stays below.
    static func target(_ traces: [[ProfileWindow]], _ configuration: PolicyConfiguration, share: Double) -> Int? {
        func predicted(_ samples: Int) -> Double {
            var configuration = configuration
            configuration.targetSamples = samples
            return meanFastShare(traces, configuration)
        }
        var low = 1, high = 200_000
        guard predicted(high) >= share else { return nil }
        // To within half a percent. More samples mean more time at the maximum rate.
        while high - low > max(low / 200, 1) {
            let middle = Int((Double(low) * Double(high)).squareRoot())
            let next = min(max(middle, low + 1), high - 1)
            if predicted(next) < share { low = next } else { high = next }
        }
        return high
    }
}
