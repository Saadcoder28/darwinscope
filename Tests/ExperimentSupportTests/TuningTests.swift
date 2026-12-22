@testable import DarwinScopeEngine
import Foundation
import SamplingPolicies
import Testing
@testable import ExperimentSupport

struct TuningTests {
    /// Two minutes at 800 samples per second. Every 10 s another function takes over.
    private func trace(_ seed: UInt64) -> [ProfileWindow] {
        var random = SplitMix64(state: seed)
        return (0..<2400).map { index in
            let main = index / 200 % 4
            return ProfileWindow(
                endUptimeNanoseconds: UInt64(index + 1) * 50_000_000, durationNanoseconds: 50_000_000, rate: 1000,
                samples: (0..<40).map { _ in
                    let function = Double.random(in: 0..<1, using: &random) < 0.8 ? main : 4
                    return .init(uptimeNanoseconds: UInt64(index) * 50_000_000, function: function + 1)
                },
                instructions: main % 2 == 0 ? 400_000_000 : 200_000_000, cycles: 100_000_000,
                targetNanoseconds: 50_000_000, profilerNanoseconds: 500_000
            )
        }
    }

    @Test func replayRepeatsTheLiveDecisions() {
        var configuration = PolicyConfiguration(kind: .targetCounters, targetSamples: 200)
        configuration.minimumRate = 25
        var policy = SamplingPolicy(configuration)
        var windows = trace(1)
        for index in windows.indices { windows[index].change = policy.observe(windows[index].forPolicy) }
        #expect(windows.count { $0.change != nil } >= 11)
        let replay = Replay.estimates(windows, configuration, functions: 6)
        #expect(replay.matches)
        #expect(replay.shares.count == windows.count)
        #expect(replay.shares.allSatisfy { abs($0.reduce(0, +) - 1) < 1e-3 })

        windows[500].change = windows[500].change == nil ? .stacks : nil
        #expect(!Replay.estimates(windows, configuration, functions: 6).matches)
    }

    @Test func choosesATargetThatSpendsTheBudget() throws {
        let traces = [trace(1), trace(2)]
        let tuning = Tuning(traces: [.s1: traces], fixed: [
            Condition(.s1, .fixedSegments, 25): 0.001, Condition(.s1, .fixedSegments, 50): 0.002,
            Condition(.s1, .fixedSegments, 1000): 0.011,
        ])
        let condition = Condition(.s1, .targetCounters, 50)
        let choice = try #require(tuning.choose(condition))
        var configuration = PolicyConfiguration(kind: .targetCounters, targetSamples: try #require(choice.targetSamples))
        configuration.minimumRate = 25
        // A tenth of the time at the high rate costs 0.002 in all.
        #expect(abs(Replay.meanFastShare(traces, configuration) - 0.1) < 0.01)
        // Without a trace or a cost there is nothing to choose from.
        #expect(tuning.choose(Condition(.s2, .targetCounters, 50)) == nil)
        #expect(tuning.choose(Condition(.s1, .targetCounters, 100)) == nil)
    }

    @Test func correctsAChoiceThatCostTooMuch() throws {
        let data = FileManager.default.temporaryDirectory.appending(path: "TuningTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: data) }
        func save(_ stage: String, _ condition: Condition, seed: Int, share: Double, samples: Int? = nil, suffix: String = "") throws {
            let directory = data.appending(path: stage)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let run = PlannedRun(id: "\(stage)-\(condition.budget)-\(seed)\(suffix)", block: 1, seed: seed, condition: condition)
            var configuration = PolicyConfiguration(kind: condition.policy!, fixedRate: condition.budget)
            configuration.targetSamples = samples ?? 0
            let files = RunFiles(directory, run.id)
            if stage == "trace" {
                let lines = try trace(UInt64(seed)).map { try JSONEncoder().encode($0) + [UInt8(ascii: "\n")] }
                try Data(lines.joined()).write(to: files.windows)
            } else {
                try Data().write(to: files.windows)
            }
            try files.write(RunRecord(
                run: run, configuration: configuration, startedAt: Date(), measuredFrom: 0, measuredSeconds: 120,
                profilerShare: share, functions: ["?"], readings: [], targetShares: [], isDisturbed: false
            ))
        }
        func fixed(_ rate: Double) -> Condition { Condition(.s1, .fixedSegments, rate) }
        let method = Condition(.s1, .targetCounters, 50)
        try save("trace", fixed(1000), seed: 1, share: 0.011)
        // The disturbed first attempt of a run does not count once there is a repeat.
        try save("floor", fixed(25), seed: 1, share: 0.5)
        try save("floor", fixed(25), seed: 1, share: 0.001, suffix: "-repeat")
        try save("baseline", fixed(50), seed: 1, share: 0.0019)
        try save("baseline", fixed(50), seed: 2, share: 0.0021)

        let first = try #require(try Tuning(data, round: 0).choose(method))
        #expect(abs(first.baselineShare - 0.002) < 1e-9 && first.checks.isEmpty)
        let samples = try #require(first.targetSamples)
        #expect(try Tuning.checkedSamples(data, before: 1).isEmpty)

        // 20% too expensive: choose again, lower.
        try save("verify-1", method, seed: 1, share: 0.0024, samples: samples)
        let second = try #require(try Tuning(data, round: 1).choose(method))
        #expect(abs(try #require(second.checks.first).mismatch - 0.2) < 1e-6)
        #expect(try #require(second.targetSamples) < samples)
        #expect(try Tuning.checkedSamples(data, before: 2) == [method: [samples]])

        // Still no fit after the last round: the closest one that was checked, from any round.
        try save("verify-2", method, seed: 1, share: 0.0018, samples: 70)
        try save("verify-3", method, seed: 1, share: 0.0023, samples: 90)
        #expect(try Tuning(data, round: 2).choose(method)?.targetSamples != 70)
        #expect(try Tuning(data, round: 3).choose(method)?.targetSamples == 70)
    }

    @Test func keepsAChoiceThatFits() throws {
        let tuning = Tuning(traces: [.s1: [trace(1)]], fixed: [
            Condition(.s1, .fixedSegments, 25): 0.001, Condition(.s1, .fixedSegments, 50): 0.002,
            Condition(.s1, .fixedSegments, 1000): 0.011,
        ], checks: [Condition(.s1, .targetCounters, 50): [(samples: 123, share: 0.00209), (samples: 99, share: 0.0015)]])
        #expect(tuning.choose(Condition(.s1, .targetCounters, 50))?.targetSamples == 123)
    }
}
