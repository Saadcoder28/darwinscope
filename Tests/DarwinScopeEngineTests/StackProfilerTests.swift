import Darwin
import Foundation
import SamplingPolicies
import Testing
@testable import DarwinScopeEngine

@Suite(.serialized) struct StackProfilerTests {
    private func launch(_ share: String) throws -> StackTarget {
        try StackTarget(launching: .syntheticWorkload, arguments: [share], in: products)
    }

    @Test func profileMatchesTheKnownSplit() throws {
        let profiler = try StackProfiler(try launch("75"), policy: PolicyConfiguration(kind: .fixedSegments, fixedRate: 400))
        try profiler.run(for: .seconds(1.5))
        // The rest is time in cpu_time, which both functions call.
        let a = try #require(profiler.profile["work_a"]), b = try #require(profiler.profile["work_b"])
        #expect(a + b > 0.7)
        #expect(abs(a / (a + b) - 0.75) < 0.1)
    }

    @Test func adaptivePolicySlowsDownOnASteadyProgram() throws {
        let profiler = try StackProfiler(try launch("50"), policy: PolicyConfiguration(kind: .targetStacks, targetSamples: 100))
        var windows: [ProfileWindow] = []
        try profiler.run(for: .seconds(1.5)) { windows.append($0) }
        #expect(windows.first?.rate == 1000)
        #expect(windows.last?.rate == 10)
        #expect(windows.suffix(10).reduce(0) { $0 + $1.samples.count } < 25)
        #expect(windows.allSatisfy { $0.profilerNanoseconds > 0 })
        // Virtual machines, such as GitHub's runners, do not count instructions or cycles.
        if try Sysctl.integer("kern.hv_vmm_present") == 0 {
            #expect(windows.allSatisfy { $0.instructions > 0 && $0.cycles > 0 })
        }
        #expect(windows.allSatisfy { $0.durationNanoseconds >= SamplingPolicy.windowNanoseconds })
        // Every sample belongs to its own window.
        for window in windows {
            #expect(window.samples.allSatisfy { window.endUptimeNanoseconds - $0.uptimeNanoseconds <= window.durationNanoseconds })
        }
    }

    @Test func stopsWhenTheTargetExits() throws {
        let target = try launch("50")
        let profiler = try StackProfiler(target, policy: PolicyConfiguration(kind: .fixedWindow))
        #expect(throws: StackSamplingError.targetExited) {
            try profiler.run(for: .seconds(5)) { _ in kill(target.pid, SIGKILL) }
        }
    }

    @Test func waitingEndsAtTheRightTime() {
        let start = Clock.uptimeNanoseconds()
        Clock.wait(until: start + 5_000_000)
        #expect(Clock.uptimeNanoseconds() >= start + 5_000_000)
        Clock.wait(until: 0)
    }
}
