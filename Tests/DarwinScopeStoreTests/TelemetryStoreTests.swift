@testable import DarwinScopeStore
import DarwinScopeTelemetry
import Foundation
import SQLite3
import Testing

@Suite struct TelemetryStoreTests {
    let directory: TemporaryDirectory
    let everything = date(0)..<date(10_000_000)

    init() throws { directory = try TemporaryDirectory() }

    /// Writes one second at a time, from `first` up to but not including `last`.
    func fill(_ store: TelemetryStore, from first: Int, to last: Int, cpu: Double = 0.5) async throws {
        for second in first..<last {
            try await store.record(snapshot(at: Double(second + 1), interval: 1, cpu: cpu, processes: [process(1, cpu: cpu)]))
        }
    }

    @Test func everyResolutionCoversTheSameTime() async throws {
        let store = try TelemetryStore(url: directory.database)
        try await fill(store, from: 600, to: 720)
        try await store.flush()
        for (resolution, count) in [(HistoryResolution.second, 120), (.tenSeconds, 12), (.minute, 2)] {
            let points = try await store.history(of: .cpuBusy, in: everything, resolution: resolution)
            #expect(points.count == count)
            #expect(points.reduce(0) { $0 + $1.value.coveredNanoseconds } == 120_000_000_000)
            #expect(points.allSatisfy { abs($0.value.mean - 0.5) < 1e-9 })
        }
    }

    @Test func gapsHaveNoPoints() async throws {
        let store = try TelemetryStore(url: directory.database)
        try await fill(store, from: 100, to: 103)
        try await fill(store, from: 110, to: 112)
        try await store.flush()
        let points = try await store.history(of: .cpuBusy, in: everything, resolution: .second)
        #expect(points.map(\.start.timeIntervalSince1970) == [100, 101, 102, 110, 111])
    }

    @Test func bucketWrittenInPartsIsMerged() async throws {
        let store = try TelemetryStore(url: directory.database)
        try await store.record(snapshot(at: 100.75, interval: 0.75, cpu: 1))
        try await store.flush()
        try await store.record(snapshot(at: 101, interval: 0.25, cpu: 0))
        try await store.flush()
        let points = try await store.history(of: .cpuBusy, in: everything, resolution: .second)
        #expect(points.count == 1)
        #expect(abs(points[0].value.mean - 0.75) < 1e-9)
        #expect(points[0].value.minimum == 0 && points[0].value.maximum == 1)
        #expect(points[0].value.coveredNanoseconds == 1_000_000_000)
    }

    @Test func rangeIncludesTheBucketItStartsIn() async throws {
        let store = try TelemetryStore(url: directory.database)
        try await fill(store, from: 100, to: 130)
        try await store.flush()
        let points = try await store.history(of: .cpuBusy, in: date(115)..<date(120), resolution: .tenSeconds)
        #expect(points.map(\.start.timeIntervalSince1970) == [110])
    }

    @Test func historySurvivesReopening() async throws {
        do {
            let store = try TelemetryStore(url: directory.database)
            try await fill(store, from: 100, to: 105)
            try await store.flush()
        }
        let store = try TelemetryStore(url: directory.database)
        #expect(try await store.history(of: .cpuBusy, in: everything, resolution: .second).count == 5)
        #expect(try await store.history(of: .cpuUsage, for: identity(1), in: everything, resolution: .second).count == 5)
    }

    @Test func ranksProcessesByCPUTime() async throws {
        let store = try TelemetryStore(url: directory.database)
        for second in 100..<110 {
            try await store.record(snapshot(at: Double(second + 1), interval: 1, processes: [
                process(1, cpu: 0.25), process(2, cpu: 2),
            ]))
        }
        try await store.flush()
        let totals = try await store.busiestProcesses(in: everything, resolution: .second)
        #expect(totals.map(\.identity.pid) == [2, 1])
        #expect(abs(totals[0].cpuSeconds - 20) < 1e-9)
        #expect(try await store.busiestProcesses(in: everything, resolution: .second, limit: 1).count == 1)
    }

    @Test func pruningFollowsEachRetention() async throws {
        var configuration = StoreConfiguration()
        configuration.retention = [.second: 60, .tenSeconds: 600, .minute: 6000]
        let store = try TelemetryStore(url: directory.database, configuration: configuration)
        try await fill(store, from: 6000, to: 6120)
        try await store.flush()

        try await store.prune(now: date(6120))
        #expect(try await store.history(of: .cpuBusy, in: everything, resolution: .second).count == 60)
        #expect(try await store.history(of: .cpuBusy, in: everything, resolution: .tenSeconds).count == 12)

        try await store.prune(now: date(7000))
        #expect(try await store.history(of: .cpuBusy, in: everything, resolution: .second).isEmpty)
        #expect(try await store.history(of: .cpuBusy, in: everything, resolution: .tenSeconds).isEmpty)
        #expect(try await store.history(of: .cpuBusy, in: everything, resolution: .minute).count == 2)
        #expect(try count("process") == 1)

        // Once nothing refers to a process, its name goes too.
        try await store.prune(now: date(20_000))
        #expect(try count("rollup") == 0)
        #expect(try count("process") == 0)
    }

    @Test func recordingPrunesByItself() async throws {
        var configuration = StoreConfiguration()
        configuration.retention = [.second: 60, .tenSeconds: 60, .minute: 60]
        let store = try TelemetryStore(url: directory.database, configuration: configuration)
        try await fill(store, from: 6000, to: 6030)
        try await fill(store, from: 9000, to: 9030)
        let points = try await store.history(of: .cpuBusy, in: everything, resolution: .second)
        #expect(points.first?.start == date(9000))
    }

    @Test func failedWritesAreRetriedThenDropped() async throws {
        let store = try TelemetryStore(url: directory.database)
        try await fill(store, from: 100, to: 101)
        let blocker = try Blocker(directory.database)
        var failures = 0
        for second in 101..<230 {
            do { try await fill(store, from: second, to: second + 1) } catch is StoreError { failures += 1 }
        }
        #expect(failures == 2, "one attempt per write interval")
        blocker.release()
        try await store.flush()
        #expect(try await store.history(of: .cpuBusy, in: everything, resolution: .second).count == 130)
        #expect(await store.droppedBuckets == 0)

        // One snapshot that completes more buckets than are kept, while writing is impossible.
        let second = try Blocker(directory.database)
        await #expect(throws: StoreError.self) {
            try await store.record(snapshot(at: 1000, interval: 500, cpu: 0.5))
        }
        #expect(await store.droppedBuckets > 0)
        second.release()
    }

    @Test func fileIsReadableByItsOwnerOnly() async throws {
        // Even if a file with looser permissions was already there.
        FileManager.default.createFile(atPath: directory.database.path, contents: nil, attributes: [.posixPermissions: 0o644])
        let store = try TelemetryStore(url: directory.database)
        try await fill(store, from: 100, to: 105)
        for suffix in ["", "-wal", "-shm"] {
            let attributes = try FileManager.default.attributesOfItem(atPath: directory.database.path + suffix)
            #expect(attributes[.posixPermissions] as? Int == 0o600, "history.sqlite\(suffix)")
        }
    }

    @Test func deleteAllLeavesNoTrace() async throws {
        let store = try TelemetryStore(url: directory.database)
        let marker = "marker-7f3a91"
        for second in 100..<170 {
            try await store.record(snapshot(at: Double(second), interval: 1, cpu: 0.5, processes: [process(1, cpu: 1, name: marker)]))
        }
        #expect(try filesContain(marker))
        try await store.deleteAll()
        #expect(try !filesContain(marker))
        try await store.flush()
        #expect(try await store.history(of: .cpuBusy, in: everything, resolution: .second).isEmpty)
        // It still works afterwards.
        try await fill(store, from: 200, to: 203)
        try await store.flush()
        #expect(try await store.history(of: .cpuBusy, in: everything, resolution: .second).count == 3)
    }

    @Test func refusesAnotherProgramsDatabase() throws {
        try execute("CREATE TABLE other (value INTEGER)")
        #expect(throws: StoreError.notAHistory) { try TelemetryStore(url: directory.database) }
        try execute("INSERT INTO other VALUES (1)")
    }

    @Test func refusesANewerSchema() throws {
        _ = try TelemetryStore(url: directory.database)
        try execute("PRAGMA user_version = 99")
        #expect(throws: StoreError.newerSchema(version: 99)) { try TelemetryStore(url: directory.database) }
    }

    @Test func refusesAFileThatIsNotADatabase() throws {
        try Data(repeating: 65, count: 4096).write(to: directory.database)
        #expect(throws: StoreError.self) { try TelemetryStore(url: directory.database) }
    }

    @Test func reportsAMissingDirectory() {
        #expect(throws: StoreError.cannotOpenFile(errno: ENOENT)) {
            try TelemetryStore(url: directory.url.appending(path: "missing/history.sqlite"))
        }
    }

    // MARK: Direct access to the file

    private func filesContain(_ text: String) throws -> Bool {
        try FileManager.default.contentsOfDirectory(at: directory.url, includingPropertiesForKeys: nil)
            .contains { try Data(contentsOf: $0).range(of: Data(text.utf8)) != nil }
    }

    private func count(_ table: String) throws -> Int {
        try Database(path: directory.database.path).run("SELECT count(*) FROM \(table)") { $0.integer(0) }[0]
    }

    private func execute(_ sql: String) throws { try Database(path: directory.database.path).execute(sql) }
}

/// Holds the database's write lock, as another process could, so that writes fail.
private struct Blocker {
    private let database: Database
    init(_ url: URL) throws {
        database = try Database(path: url.path)
        try database.execute("BEGIN IMMEDIATE")
    }
    func release() { try? database.execute("ROLLBACK") }
}
