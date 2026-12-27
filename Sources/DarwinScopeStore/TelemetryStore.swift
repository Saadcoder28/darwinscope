import DarwinScopeTelemetry
import Foundation

public struct HistoryPoint: Sendable, Hashable {
    public var start: Date
    public var resolution: HistoryResolution
    public var value: Rollup
}

public struct ProcessTotal: Sendable, Hashable {
    public var identity: ProcessIdentity
    public var name: String
    public var executablePath: String?
    /// CPU time in the recorded buckets. Only the largest processes of each bucket are
    /// recorded, so this is a lower bound.
    public var cpuSeconds: Double
}

public struct StoreConfiguration: Sendable, Hashable {
    /// How long each resolution is kept, in seconds.
    public var retention: [HistoryResolution: Int] = [
        .second: 3_600, .tenSeconds: 86_400, .minute: 30 * 86_400,
    ]
    /// Processes recorded per bucket: this many by CPU and as many by memory.
    public var processLimit = 10
    /// Time between writes to disk, in seconds. A crash loses at most this much plus the
    /// buckets still being filled, and another process reading the file is this far behind.
    /// Every write changes a page for each process and metric, however few values are new, so
    /// writing six times as often as this wrote three times as much.
    public var writeInterval = 60

    public init() {}
}

/// History of telemetry, aggregated and kept in a local SQLite database with bounded size.
///
/// Process names and paths are personal data: the file is readable by its owner only, and
/// `deleteAll()` removes everything.
public actor TelemetryStore {
    static let schemaVersion = 1
    /// Finished buckets held in memory while the database cannot be written.
    static let maximumPending = 200
    private static let pruneInterval = 600
    /// Rows about the whole system use this in place of a process.
    private static let systemSubject = 0

    private let database: Database
    private let configuration: StoreConfiguration
    private var builders: [BucketBuilder]
    private var pending: [Bucket] = []
    private var lastWrite: Date?
    private var lastPrune: Date?
    /// Finished buckets discarded because the database stayed unwritable.
    public private(set) var droppedBuckets = 0

    public init(url: URL, configuration: StoreConfiguration = StoreConfiguration()) throws {
        database = try Database(path: url.path(percentEncoded: false))
        self.configuration = configuration
        builders = HistoryResolution.allCases.map {
            BucketBuilder(resolution: $0, processLimit: configuration.processLimit)
        }
        try Self.prepareSchema(database)
    }

    private static func prepareSchema(_ database: Database) throws {
        let version = try database.run("PRAGMA user_version") { $0.integer(0) }.first ?? 0
        guard version <= schemaVersion else { throw StoreError.newerSchema(version: version) }
        // Never add tables to another program's database.
        let tables = try database.run("SELECT count(*) FROM sqlite_schema") { $0.integer(0) }.first ?? 0
        guard version > 0 || tables == 0 else { throw StoreError.notAHistory }
        // With a write-ahead log and NORMAL, a power cut can lose the last writes but cannot
        // corrupt the file. That is a fair trade for telemetry.
        try database.execute("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL; PRAGMA secure_delete = ON;")
        guard version == 0 else { return }
        try database.transaction {
            try database.execute("""
                CREATE TABLE process (
                    id INTEGER PRIMARY KEY,
                    pid INTEGER NOT NULL,
                    start_us INTEGER NOT NULL,
                    name TEXT NOT NULL,
                    path TEXT,
                    UNIQUE (pid, start_us)
                );
                CREATE TABLE rollup (
                    resolution INTEGER NOT NULL,
                    subject INTEGER NOT NULL,
                    metric INTEGER NOT NULL,
                    bucket INTEGER NOT NULL,
                    mean REAL NOT NULL,
                    minimum REAL NOT NULL,
                    maximum REAL NOT NULL,
                    covered_ns INTEGER NOT NULL,
                    PRIMARY KEY (resolution, subject, metric, bucket)
                ) WITHOUT ROWID;
                CREATE INDEX rollup_by_time ON rollup (resolution, bucket);
                PRAGMA user_version = \(schemaVersion);
                """)
        }
    }

    // MARK: Recording

    /// Adds a snapshot. Throws when a write fails; finished buckets are then kept and retried
    /// with the next write, up to a limit.
    public func record(_ snapshot: TelemetrySnapshot) throws {
        for index in builders.indices { pending += builders[index].add(snapshot) }
        defer { dropExcessPending() }
        guard isDue(lastWrite, every: configuration.writeInterval, at: snapshot.date) else { return }
        // Set before trying, so that a failure is retried at the normal pace and not on every
        // snapshot.
        lastWrite = snapshot.date
        try write()
        if isDue(lastPrune, every: Self.pruneInterval, at: snapshot.date) {
            lastPrune = snapshot.date
            try prune(now: snapshot.date)
        }
    }

    /// A last time in the future means that the clock was set back: act rather than wait for it.
    private func isDue(_ last: Date?, every seconds: Int, at now: Date) -> Bool {
        guard let last else { return true }
        return !(0..<Double(seconds)).contains(now.timeIntervalSince(last))
    }

    private func dropExcessPending() {
        let excess = pending.count - Self.maximumPending
        guard excess > 0 else { return }
        droppedBuckets += excess
        pending.removeFirst(excess)
    }

    /// Writes everything, including buckets still being filled. Call it before quitting.
    public func flush() throws {
        for index in builders.indices {
            if let bucket = builders[index].finish() { pending.append(bucket) }
        }
        defer { dropExcessPending() }
        try write()
    }

    private func write() throws {
        guard !pending.isEmpty else { return }
        try database.transaction {
            for bucket in pending {
                for (metric, rollup) in bucket.system {
                    try insert(bucket, Self.systemSubject, metric.rawValue, rollup)
                }
                for (identity, process) in bucket.processes {
                    let subject = try subject(for: identity, process)
                    for (metric, rollup) in process.metrics {
                        try insert(bucket, subject, metric.rawValue, rollup)
                    }
                }
            }
        }
        pending.removeAll(keepingCapacity: true)
    }

    private func insert(_ bucket: Bucket, _ subject: Int, _ metric: Int, _ rollup: Rollup) throws {
        // The same bucket can arrive twice, after a flush or a restart: combine the two.
        try database.run("""
            INSERT INTO rollup VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT DO UPDATE SET
                mean = (mean * covered_ns + excluded.mean * excluded.covered_ns) / (covered_ns + excluded.covered_ns),
                minimum = min(minimum, excluded.minimum),
                maximum = max(maximum, excluded.maximum),
                covered_ns = covered_ns + excluded.covered_ns
            """, [
                .integer(bucket.resolution.rawValue), .integer(subject), .integer(metric), .integer(bucket.start),
                .real(rollup.mean), .real(rollup.minimum), .real(rollup.maximum),
                .integer(Int(rollup.coveredNanoseconds)),
            ])
    }

    private func subject(for identity: ProcessIdentity, _ process: ProcessRollup) throws -> Int {
        try database.run("""
            INSERT INTO process (pid, start_us, name, path) VALUES (?, ?, ?, ?)
            ON CONFLICT (pid, start_us) DO UPDATE SET
                name = excluded.name, path = excluded.path
            RETURNING id
            """, [
                .integer(Int(identity.pid)), .integer(Int(identity.startTimeMicroseconds)), .text(process.name),
                process.path.map { .text($0) } ?? .null,
            ]) { $0.integer(0) }[0]
    }

    func prune(now: Date) throws {
        let seconds = Int(now.timeIntervalSince1970)
        try database.transaction {
            for resolution in HistoryResolution.allCases {
                let cutoff = seconds - (configuration.retention[resolution] ?? 0)
                try database.run("DELETE FROM rollup WHERE resolution = ? AND bucket < ?",
                                 [.integer(resolution.rawValue), .integer(cutoff)])
            }
            // Names are personal data: keep them only while some history refers to them.
            try database.run("""
                DELETE FROM process WHERE NOT EXISTS (
                    SELECT 1 FROM rollup WHERE subject = process.id AND resolution IN (1, 10, 60)
                )
                """)
        }
    }

    /// Erases all history, including what is not written yet.
    public func deleteAll() throws {
        for index in builders.indices { _ = builders[index].finish() }
        pending = []
        try database.transaction {
            try database.execute("DELETE FROM rollup; DELETE FROM process;")
        }
        // Empty the log too, which still holds the old pages.
        try database.execute("VACUUM; PRAGMA wal_checkpoint(TRUNCATE);")
    }

    // MARK: Reading

    // Reads cover finished buckets. They first try to write those still in memory; if that fails
    // they return what is on disk, and `record` reports the error.

    /// Periods that were not observed have no point; they are not filled in.
    public func history(
        of metric: SystemMetric, in range: Range<Date>, resolution: HistoryResolution
    ) throws -> [HistoryPoint] {
        try points(subject: Self.systemSubject, metric: metric.rawValue, range, resolution)
    }

    /// Has points only for periods when the process was among the largest.
    public func history(
        of metric: ProcessMetric, for process: ProcessIdentity, in range: Range<Date>, resolution: HistoryResolution
    ) throws -> [HistoryPoint] {
        let subject = try database.run(
            "SELECT id FROM process WHERE pid = ? AND start_us = ?",
            [.integer(Int(process.pid)), .integer(Int(process.startTimeMicroseconds))]
        ) { $0.integer(0) }.first
        guard let subject else { return [] }
        return try points(subject: subject, metric: metric.rawValue, range, resolution)
    }

    public func busiestProcesses(
        in range: Range<Date>, resolution: HistoryResolution, limit: Int = 10
    ) throws -> [ProcessTotal] {
        try? write()
        return try database.run("""
            SELECT pid, start_us, name, path, sum(mean * covered_ns) / 1e9 AS cpu_seconds
            FROM rollup JOIN process ON process.id = rollup.subject
            WHERE resolution = ? AND bucket >= ? AND bucket < ? AND metric = ?
            GROUP BY process.id ORDER BY cpu_seconds DESC LIMIT ?
            """, Self.bounds(range, resolution) + [.integer(ProcessMetric.cpuUsage.rawValue), .integer(limit)]) { row in
                ProcessTotal(
                    identity: ProcessIdentity(pid: Int32(row.integer(0)), startTimeMicroseconds: UInt64(row.integer(1))),
                    name: row.text(2) ?? "",
                    executablePath: row.text(3),
                    cpuSeconds: row.real(4)
                )
            }
    }

    private func points(
        subject: Int, metric: Int, _ range: Range<Date>, _ resolution: HistoryResolution
    ) throws -> [HistoryPoint] {
        try? write()
        return try database.run("""
            SELECT bucket, mean, minimum, maximum, covered_ns FROM rollup
            WHERE resolution = ? AND bucket >= ? AND bucket < ? AND subject = ? AND metric = ?
            ORDER BY bucket
            """, Self.bounds(range, resolution) + [.integer(subject), .integer(metric)]) { row in
                HistoryPoint(
                    start: Date(timeIntervalSince1970: Double(row.integer(0))),
                    resolution: resolution,
                    value: Rollup(
                        mean: row.real(1), minimum: row.real(2), maximum: row.real(3),
                        coveredNanoseconds: UInt64(row.integer(4))
                    )
                )
            }
    }

    /// Includes the bucket that contains the start of the range.
    private static func bounds(_ range: Range<Date>, _ resolution: HistoryResolution) -> [Database.Value] {
        let width = Double(resolution.seconds)
        let lower = Int((range.lowerBound.timeIntervalSince1970 / width).rounded(.down) * width)
        let upper = Int(range.upperBound.timeIntervalSince1970.rounded(.up))
        return [.integer(resolution.rawValue), .integer(lower), .integer(upper)]
    }
}
