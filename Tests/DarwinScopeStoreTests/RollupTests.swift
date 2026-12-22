@testable import DarwinScopeStore
import DarwinScopeTelemetry
import Foundation
import Testing

@Suite struct RollupTests {
    @Test func combinesPeriodsByTheTimeTheyCover() {
        let short = Rollup(mean: 1, minimum: 0, maximum: 2, coveredNanoseconds: 1)
        let long = Rollup(mean: 5, minimum: 4, maximum: 9, coveredNanoseconds: 3)
        #expect(short.combined(with: long) == Rollup(mean: 4, minimum: 0, maximum: 9, coveredNanoseconds: 4))
        let empty = Rollup(mean: 1, minimum: 1, maximum: 1, coveredNanoseconds: 0)
        #expect(empty.combined(with: empty) == empty)
    }

    @Test func meanIsWeightedByTime() {
        var rollup = Rollup(1, for: 900)
        rollup.add(0, for: 100)
        #expect(abs(rollup.mean - 0.9) < 1e-12)
        #expect(rollup.minimum == 0 && rollup.maximum == 1)
        #expect(rollup.coveredNanoseconds == 1000)
    }
}

@Suite struct BucketBuilderTests {
    @Test func firstSnapshotHasNoSpanToRecord() {
        var builder = BucketBuilder(resolution: .second, processLimit: 10)
        let finished = builder.add(snapshot(at: 100, interval: nil, cpu: 1))
        #expect(finished.isEmpty)
        let last = builder.finish()
        #expect(last == nil)
    }

    @Test func intervalAcrossABoundaryIsShared() throws {
        var builder = BucketBuilder(resolution: .second, processLimit: 10)
        let finished = builder.add(snapshot(at: 100.25, interval: 1, cpu: 0.5))
        let first = try #require(finished.first)
        let last = builder.finish()
        let second = try #require(last)
        #expect(first.start == 99 && second.start == 100)
        #expect(first.system[.cpuBusy]?.coveredNanoseconds == 750_000_000)
        #expect(second.system[.cpuBusy]?.coveredNanoseconds == 250_000_000)
    }

    @Test func longIntervalFillsEveryBucketItCovers() {
        var builder = BucketBuilder(resolution: .tenSeconds, processLimit: 10)
        let finished = builder.add(snapshot(at: 160, interval: 60, cpu: 0.5))
        #expect(finished.map(\.start) == [100, 110, 120, 130, 140])
        let last = builder.finish()
        #expect(last?.start == 150)
    }

    @Test func gapsAreNotFilled() {
        var builder = BucketBuilder(resolution: .second, processLimit: 10)
        _ = builder.add(snapshot(at: 101, interval: 1, cpu: 0.5))
        // Asleep, or snapshots dropped: the interval covers only the last second.
        let finished = builder.add(snapshot(at: 200, interval: 1, cpu: 0.5))
        #expect(finished.map(\.start) == [100])
        let last = builder.finish()
        #expect(last?.start == 199)
    }

    @Test func overlappingIntervalsCountOnce() {
        var builder = BucketBuilder(resolution: .second, processLimit: 10)
        _ = builder.add(snapshot(at: 100.5, interval: 0.5, cpu: 1))
        // The wall clock was slewed, so this interval appears to start before the last one ended.
        _ = builder.add(snapshot(at: 100.75, interval: 0.5, cpu: 1))
        let last = builder.finish()
        #expect(last?.system[.cpuBusy]?.coveredNanoseconds == 750_000_000)
    }

    @Test func clockSetBackStartsAnEarlierBucket() {
        var builder = BucketBuilder(resolution: .second, processLimit: 10)
        _ = builder.add(snapshot(at: 501, interval: 1, cpu: 1))
        let finished = builder.add(snapshot(at: 101, interval: 1, cpu: 1))
        #expect(finished.map(\.start) == [500])
        let last = builder.finish()
        #expect(last?.start == 100)
    }

    @Test func missingValuesAreNotZero() throws {
        var builder = BucketBuilder(resolution: .second, processLimit: 10)
        _ = builder.add(snapshot(at: 101, interval: 1, cpu: nil, processes: [
            process(1, cpu: nil, memory: 5), process(2, metrics: .restricted),
        ]))
        let last = builder.finish()
        let bucket = try #require(last)
        #expect(bucket.system.isEmpty)
        #expect(bucket.processes.count == 1)
        #expect(bucket.processes[identity(1)]?.metrics[.cpuUsage] == nil)
        #expect(bucket.processes[identity(1)]?.metrics[.physicalFootprintBytes]?.mean == 5)
    }

    @Test func keepsTheLargestByCPUAndByMemory() {
        var builder = BucketBuilder(resolution: .second, processLimit: 1)
        _ = builder.add(snapshot(at: 101, interval: 1, processes: [
            process(1, cpu: 0.9, memory: 1), process(2, cpu: 0.1, memory: 900), process(3, cpu: 0.5, memory: 500),
        ]))
        let last = builder.finish()
        #expect(last.map { Set($0.processes.keys) } == [identity(1), identity(2)])
    }
}
