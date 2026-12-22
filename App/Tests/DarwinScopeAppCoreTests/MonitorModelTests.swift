import DarwinScopeTelemetry
import Foundation
import Testing
@testable import DarwinScopeAppCore

@MainActor @Suite struct MonitorModelTests {
    /// Hands the test control of the stream.
    private final class ManualSource: TelemetrySource {
        let host = MockTelemetrySource().host
        let sessions = AsyncStream.makeStream(of: AsyncStream<TelemetrySnapshot>.Continuation.self)

        func snapshots(configuration: SamplingConfiguration) -> AsyncStream<TelemetrySnapshot> {
            AsyncStream { sessions.continuation.yield($0) }
        }

        func inspect(_ process: ProcessIdentity) async throws -> ProcessDetail {
            throw ProcessInspectionError.notRunning
        }
    }

    private func wait(until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            try #require(ContinuousClock.now < deadline, "Timed out")
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    @Test func recordsThenReportsAnEndedStream() async throws {
        let source = ManualSource()
        let model = MonitorModel(source: source)
        model.start()
        #expect(model.status == .running)
        var sessions = source.sessions.stream.makeAsyncIterator()
        let stream = try #require(await sessions.next())
        for snapshot in snapshots(3) { stream.yield(snapshot) }
        stream.finish()
        try await wait { model.status == .ended }
        #expect(model.history.system.count == 3)
        #expect(model.latest?.sequence == 2)
    }

    @Test func changingTheIntervalReplacesTheSession() async throws {
        let source = ManualSource()
        let model = MonitorModel(source: source)
        var sessions = source.sessions.stream.makeAsyncIterator()
        model.start()
        let old = try #require(await sessions.next())
        model.setInterval(.seconds(2))
        let new = try #require(await sessions.next())
        let all = snapshots(2)
        old.yield(all[0])
        new.yield(all[1])
        try await wait { model.latest != nil }
        #expect(model.latest?.sequence == 1)
        #expect(model.history.system.count == 1)
        #expect(model.status == .running)
    }

    @Test func pauseStopsRecording() async throws {
        let model = MonitorModel(source: MockTelemetrySource(), interval: .milliseconds(10))
        model.start()
        try await wait { model.history.system.count >= 3 }
        model.pause()
        let count = model.history.system.count
        try await Task.sleep(for: .milliseconds(60))
        #expect(model.history.system.count == count)
        #expect(model.status == .paused)
    }

    @Test func selectionOutlivesTheProcess() throws {
        let model = MonitorModel(source: ManualSource())
        let all = snapshots(21)
        for snapshot in all[...12] { model.receive(snapshot) }
        let transient = try #require(all[10].started.first)
        model.selection = transient
        #expect(model.isSelectionRunning)
        for snapshot in all[13...] { model.receive(snapshot) }
        #expect(!model.isSelectionRunning)
        #expect(model.selectedSample?.name == "clang")
        #expect(model.history.points(for: transient).count == 10)
        model.selection = nil
        #expect(model.selectedSample == nil)
    }

    @Test func inspectsNothingByDefault() async throws {
        // The mock would answer for Safari; the policy must refuse first.
        let safari = try #require(snapshots(1)[0].processes.first { $0.name == "Safari" })
        let locked = MonitorModel(source: MockTelemetrySource())
        await #expect(throws: InspectionNotAllowed.self) { try await locked.inspect(safari) }
        let sample = MonitorModel(source: MockTelemetrySource(), inspectionPolicy: .sampleData)
        #expect(try await sample.inspect(safari).threads.count == 31)
    }

    @Test func clampsTheInterval() {
        let model = MonitorModel(source: ManualSource(), interval: .zero)
        #expect(model.interval == SamplingConfiguration.allowedIntervals.lowerBound)
    }
}
