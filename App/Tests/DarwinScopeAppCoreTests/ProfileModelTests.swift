import DarwinScopeTelemetry
import Foundation
import Testing
@testable import DarwinScopeAppCore

@MainActor @Suite struct ProfileModelTests {
    private let targets = ProfileTarget.testPrograms(in: URL(filePath: "/programs"))

    private func wait(_ model: ProfileModel, until condition: (ProfileModel) -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition(model) {
            try #require(ContinuousClock.now < deadline, "Timed out")
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func report(_ seconds: Double, samples: Int, ending: ProfileReport.Ending? = nil) -> ProfileReport {
        ProfileReport(
            program: "p", method: .adaptive, seconds: seconds, functions: [], sampleCount: samples, changeCount: 0,
            profilerShare: 0, programCores: 1, ending: ending
        )
    }

    @Test func offersOnlyTheTestPrograms() {
        #expect(targets.map(\.program.path) == ["/programs/PhaseWorkload", "/programs/AlgorithmWorkload", "/programs/SyntheticWorkload"])
    }

    @Test func rateIsWhatEachReportAdds() {
        let model = ProfileModel(source: MockProfileSource(), targets: targets)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        model.receive(report(1, samples: 400), date: now)
        model.receive(report(3, samples: 440), date: now.addingTimeInterval(2))
        // Too soon after the last one for a rate, but the totals count.
        model.receive(report(3.01, samples: 441, ending: .timeUp), date: now.addingTimeInterval(2.01))
        #expect(model.rates.map(\.y) == [400, 20])
        #expect(model.rates.map(\.x) == [now, now.addingTimeInterval(2)])
        #expect(model.report?.sampleCount == 441)
        #expect(model.status == .finished(.timeUp))
    }

    @Test func runsToTheEndAndCanRunAgain() async throws {
        let model = ProfileModel(source: MockProfileSource(pace: .milliseconds(1)), targets: targets)
        model.seconds = 3
        // Many times, because the next run starts just as the last one winds down.
        for _ in 0..<50 {
            model.start()
            #expect(model.status == .running)
            #expect(model.report == nil && model.rates.isEmpty)
            // Yields rather than sleeps, to notice the end before the old run has wound down.
            while model.status == .running { await Task.yield() }
            #expect(model.status == .finished(.timeUp))
            #expect(model.report?.seconds == 3)
        }
    }

    @Test func stoppingKeepsTheResult() async throws {
        let model = ProfileModel(source: MockProfileSource(pace: .milliseconds(20)), targets: targets)
        model.start()
        try await wait(model) { $0.report != nil }
        model.stop()
        let kept = model.report
        #expect(model.status == .stopped)
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.report == kept)
        #expect(model.status == .stopped)
    }

    /// The end of a stopped run must not touch the one started right after it.
    @Test func aStoppedRunDoesNotDisturbTheNext() async throws {
        let model = ProfileModel(source: MockProfileSource(pace: .milliseconds(20)), targets: targets)
        model.start()
        try await wait(model) { $0.report != nil }
        model.stop()
        model.start()
        try await Task.sleep(for: .milliseconds(10))
        #expect(model.status == .running)
        try await wait(model) { $0.report != nil }
        // Every report since the new start, and none from before it.
        #expect(Double(model.rates.count) == model.report?.seconds)
        model.stop()
    }

    @Test(arguments: [
        (ProfilingError.launchFailed(errno: ENOENT), "Could not start PhaseWorkload: No such file or directory."),
        (.notCooperating, "PhaseWorkload did not give DarwinScope access to itself, so it was ended."),
        (.symbolsUnavailable, "Could not read the function names in PhaseWorkload."),
        (.systemError(mach: 5), "Could not profile PhaseWorkload: system error 5."),
    ])
    func saysWhatWentWrong(error: ProfilingError, message: String) async throws {
        let model = ProfileModel(source: FailingSource(error: error), targets: targets)
        model.start()
        try await wait(model) { $0.status != .running }
        #expect(model.status == .failed(message))
    }

    @Test func aStreamWithoutReportsIsAFailure() async throws {
        let model = ProfileModel(source: FailingSource(error: nil), targets: targets)
        model.start()
        try await wait(model) { $0.status != .running }
        #expect(model.status == .failed("The profile ended without a result."))
    }

    @Test func mockAddsUp() throws {
        for method in ProfileModel.methods {
            let reports = MockProfileSource.reports(for: ProfileRequest(program: targets[0].program, method: method, seconds: 30))
            #expect(reports.count == 30)
            for report in reports {
                #expect(abs(report.functions.reduce(0) { $0 + $1.share } - 1) < 1e-9)
                #expect(report.functions.reduce(0) { $0 + $1.samples } == report.sampleCount)
            }
            #expect(reports.map(\.ending).filter { $0 != nil } == [.timeUp])
        }
    }
}

private struct FailingSource: ProfileSource {
    let error: ProfilingError?
    func profile(_ request: ProfileRequest) -> AsyncThrowingStream<ProfileReport, any Error> {
        AsyncThrowingStream { $0.finish(throwing: error) }
    }
}
