import Darwin
import DarwinScopeTelemetry
import ExperimentSupport
import Foundation
import SamplingPolicies
import Testing
@testable import DarwinScopeEngine

@Suite struct ProfileSummaryTests {
    private func window(_ functions: [Int], change: DetectedChange? = nil) -> ProfileWindow {
        ProfileWindow(
            endUptimeNanoseconds: 0, durationNanoseconds: 50_000_000, rate: 100,
            samples: functions.map { .init(uptimeNanoseconds: 0, function: $0) }, instructions: 0, cycles: 0,
            targetNanoseconds: 25_000_000, profilerNanoseconds: 500_000, change: change
        )
    }

    /// Many samples in function 1 for one window, then few in function 2 for three.
    private func report(_ policy: PolicyKind) -> ProfileReport {
        var summary = ProfileSummary(policy)
        summary.add(window([1, 1, 1, 1, 1, 1]), estimate: [1: 1])
        summary.add(window([2], change: .counters), estimate: [2: 1])
        summary.add(window([]), estimate: [2: 1])
        summary.add(window([2]), estimate: [2: 1])
        return summary.report(program: "p", method: .adaptive, ending: .timeUp) { ["?", "one", "two"][$0] }
    }

    @Test func adaptiveSharesFollowTimeAndNotSamples() {
        let report = report(.targetCounters)
        #expect(report.functions.map(\.name) == ["two", "one"])
        #expect(report.functions.map(\.share) == [0.75, 0.25])
        #expect(report.functions.map(\.currentShare) == [1, 0])
        #expect(report.functions.map(\.samples) == [2, 6])
    }

    @Test func fixedSharesAreCounts() {
        #expect(report(.fixedSegments).functions.map(\.share) == [0.75, 0.25])
        #expect(report(.fixedSegments).functions.map(\.name) == ["one", "two"])
    }

    @Test func totals() {
        let report = report(.targetCounters)
        #expect(report.sampleCount == 8)
        #expect(report.changeCount == 1)
        #expect(abs(report.seconds - 0.2) < 1e-9)
        #expect(abs(report.programCores - 0.5) < 1e-9)
        #expect(abs(report.profilerShare - 0.01) < 1e-9)
    }

    @Test func emptyRunHasNoFunctions() {
        let report = ProfileSummary(.targetCounters).report(program: "p", method: .adaptive, ending: .programEnded) { _ in nil }
        #expect(report.functions.isEmpty)
        #expect(report.profilerShare == 0)
    }

    /// What people use has to be what was evaluated. Only the sample target differs, because the
    /// experiments tuned it for each workload.
    @Test func adaptiveSamplingUsesTheEvaluatedSettings() throws {
        let evaluated = try #require(Stage.first.runs.map(\.condition).first { $0.policy == .targetCounters && $0.budget == 50 })
        var expected = try #require(evaluated.configuration([evaluated.workload.rawValue: ["50": ["target-counters": 1]]]))
        let used = LiveProfileSource.policy(for: .adaptive)
        expected.targetSamples = used.targetSamples
        // Adaptive policies ignore it.
        expected.fixedRate = used.fixedRate
        #expect(used == expected)
        #expect(used.minimumRate == 25)
    }

    @Test func namesAreReadableWhereTheSystemCanTranslateThem() {
        #expect(LiveProfileSource.readableName("work_a") == "work_a")
        #expect(LiveProfileSource.readableName("$s not a name") == "$s not a name")
        #if compiler(>=6.4)
        if #available(macOS 27, *) { #expect(LiveProfileSource.readableName("$s4main3fooyyF") == "main.foo() -> ()") }
        #endif
    }
}

extension LiveTargetTests {
    @Suite struct ProfileSourceTests {
        private func request(_ method: SamplingMethod, seconds: Double) -> ProfileRequest {
            ProfileRequest(program: products.appending(path: "SyntheticWorkload"), arguments: ["75"], method: method, seconds: seconds)
        }

        /// Process IDs of running test programs that this process started.
        private func programs() -> [pid_t] {
            var children = [pid_t](repeating: 0, count: 256)
            let count = proc_listchildpids(getpid(), &children, Int32(children.count * MemoryLayout<pid_t>.size))
            return children.prefix(Int(max(count, 0))).filter { pid in
                var name = [UInt8](repeating: 0, count: 64)
                let length = proc_name(pid, &name, UInt32(name.count))
                return String(decoding: name.prefix(Int(max(length, 0))), as: UTF8.self) == "SyntheticWorkload"
            }
        }

        @Test(arguments: [SamplingMethod.adaptive, .fixed(rate: 400)])
        func reportsTheKnownSplit(_ method: SamplingMethod) async throws {
            let output = OutputLog()
            var reports: [ProfileReport] = []
            for try await report in LiveProfileSource(onOutput: output.append).profile(request(method, seconds: 2.5)) { reports.append(report) }
            let last = try #require(reports.last)
            #expect(last.ending == .timeUp)
            #expect(reports.dropLast().allSatisfy { $0.ending == nil })
            #expect(reports.count >= 2)
            #expect(last.program == "SyntheticWorkload" && last.method == method)
            #expect(last.seconds >= 2.5)
            let a = try #require(last.functions.first { $0.name == "work_a" }), b = try #require(last.functions.first { $0.name == "work_b" })
            #expect(abs(a.share / (a.share + b.share) - 0.75) < 0.15)
            #expect(abs(last.functions.reduce(0) { $0 + $1.share } - 1) < 1e-6)
            #expect(last.functions.reduce(0) { $0 + $1.samples } == last.sampleCount)
            #expect(last.profilerShare > 0 && last.programCores > 0)
            #expect(output.text.contains("work_a"))
        }

        @Test func keepsTheResultWhenTheProgramEnds() async throws {
            var last: ProfileReport?
            for try await report in LiveProfileSource().profile(request(.fixed(rate: 200), seconds: 30)) {
                last = report
                for pid in programs() { kill(pid, SIGKILL) }
            }
            #expect(last?.ending == .programEnded)
            #expect((last?.sampleCount ?? 0) > 0)
        }

        @Test func endsTheProgramWhenNobodyListens() async throws {
            for try await _ in LiveProfileSource().profile(request(.adaptive, seconds: 30)) {
                #expect(programs().count == 1)
                break
            }
            for _ in 0..<100 where !programs().isEmpty { try await Task.sleep(for: .milliseconds(50)) }
            #expect(programs().isEmpty)
        }

        @Test func refusesOtherPrograms() async {
            await #expect(throws: ProfilingError.launchFailed(errno: ENOENT)) {
                for try await _ in LiveProfileSource().profile(ProfileRequest(program: URL(filePath: "/nonexistent"))) {}
            }
            await #expect(throws: ProfilingError.notCooperating) {
                for try await _ in LiveProfileSource().profile(ProfileRequest(program: URL(filePath: "/bin/sleep"), arguments: ["30"])) {}
            }
        }
    }
}

private final class OutputLog: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
    func append(_ more: Data) { lock.withLock { data += more } }
}
