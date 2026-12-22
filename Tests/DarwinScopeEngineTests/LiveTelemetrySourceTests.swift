import DarwinScopeTelemetry
import Foundation
import Testing
@testable import DarwinScopeEngine

@Suite struct ScheduleTests {
    let start = SuspendingClock().now

    @Test func keepsToMultiplesOfTheInterval() {
        let next = LiveTelemetrySource.nextDeadline(
            after: start, now: start.advanced(by: .milliseconds(30)), interval: .milliseconds(100))
        #expect(next == start.advanced(by: .milliseconds(100)))
    }

    @Test func skipsMissedDeadlines() {
        let next = LiveTelemetrySource.nextDeadline(
            after: start, now: start.advanced(by: .milliseconds(350)), interval: .milliseconds(100))
        #expect(next == start.advanced(by: .milliseconds(400)))
        let exact = LiveTelemetrySource.nextDeadline(
            after: start, now: start.advanced(by: .milliseconds(300)), interval: .milliseconds(100))
        #expect(exact == start.advanced(by: .milliseconds(400)))
    }

    @Test(.timeLimit(.minutes(1))) func cancellationEndsALongSleep() async {
        let task = Task { await LiveTelemetrySource.tick(every: .seconds(3600)) {} }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await task.value
    }
}

@Suite struct CachedTests {
    @Test func refreshesOnlyWhenOldEnough() {
        var cached = Cached<Int>(refresh: 100)
        #expect(cached.isDue(at: 0))
        cached.store(1, at: 0)
        #expect(!cached.isDue(at: 99))
        #expect(cached.isDue(at: 100))
    }

    @Test func aFailureClearsTheOldValue() {
        var cached = Cached<Int>(refresh: 100)
        cached.store(1, at: 0)
        cached.store(nil, at: 100)
        #expect(cached.value == nil)
    }
}

@Suite struct LiveTelemetrySourceTests {
    let source = LiveTelemetrySource()

    @Test(.timeLimit(.minutes(1))) func deliversCompleteSnapshots() async throws {
        var snapshots: [TelemetrySnapshot] = []
        // Room for all of them: other tests can keep a small machine too busy to read each one in time.
        let configuration = SamplingConfiguration(interval: .milliseconds(300), bufferCapacity: 100)
        for await snapshot in source.snapshots(configuration: configuration) {
            snapshots.append(snapshot)
            if snapshots.count == 3 { break }
        }
        let first = try #require(snapshots.first), last = try #require(snapshots.last)
        #expect(snapshots.map(\.sequence) == [0, 1, 2])
        #expect(first.intervalNanoseconds == nil && first.cpu == nil && first.memory != nil)
        #expect(last.cpu?.cores.count == source.host.logicalCoreCount)
        #expect(last.processes.contains { $0.metrics.value?.cpuUsage != nil })
        #expect(last.overhead.wallNanoseconds > 0)
        #expect(snapshots.flatMap { $0.issues } == [])
        let interval = try #require(last.intervalNanoseconds)
        #expect(interval > 200_000_000)
    }

    @Test(.timeLimit(.minutes(1))) func aSlowConsumerLosesTheOldestSnapshots() async throws {
        let configuration = SamplingConfiguration(interval: .milliseconds(10), bufferCapacity: 2)
        var iterator = source.snapshots(configuration: configuration).makeAsyncIterator()
        let first = try #require(await iterator.next())
        try await Task.sleep(for: .milliseconds(500))
        let second = try #require(await iterator.next())
        #expect(second.sequence > first.sequence + 1)
    }

    @Test func snapshotsSurviveJSON() async throws {
        var iterator = source.snapshots(configuration: SamplingConfiguration()).makeAsyncIterator()
        let snapshot = try #require(await iterator.next())
        let decoded = try JSONDecoder().decode(TelemetrySnapshot.self, from: JSONEncoder().encode(snapshot))
        #expect(decoded == snapshot)
    }
}
