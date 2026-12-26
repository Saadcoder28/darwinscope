import Foundation

/// One complete observation of the system.
public struct TelemetrySnapshot: Sendable, Hashable, Codable, Identifiable {
    /// Increases by one for each snapshot taken. A gap means snapshots were dropped because
    /// the consumer fell behind.
    public var sequence: UInt64
    /// Wall-clock time, for display. It can jump; use `uptimeNanoseconds` for arithmetic.
    public var date: Date
    /// Monotonic time that does not advance during system sleep.
    public var uptimeNanoseconds: UInt64
    /// Measured time since the previous snapshot; nil on the first.
    public var intervalNanoseconds: UInt64?

    /// Nil on the first snapshot (a load needs two readings) or when collection failed.
    /// The kernel counts in 10 ms ticks, so this is refreshed at most every 250 ms and
    /// repeats in between.
    public var cpu: CPUSample?
    /// Nil when collection failed. The kernel limits how often it gives fresh answers, so this
    /// is refreshed at most about once a second and repeats in between.
    public var memory: MemorySample?
    /// Nil when collection failed, and in snapshots from before this was collected.
    public var network: NetworkSample?
    public var processes: [ProcessSample]
    /// Processes that appeared since the previous snapshot; empty on the first.
    public var started: [ProcessIdentity]
    /// Processes that disappeared since the previous snapshot. Processes that start and exit
    /// between two snapshots are never seen.
    public var exited: [ProcessIdentity]

    /// What this snapshot cost to collect.
    public var overhead: CollectionOverhead
    /// Parts that could not be collected. The rest of the snapshot is still valid.
    public var issues: [CollectionIssue]

    public var id: UInt64 { sequence }

    public init(
        sequence: UInt64,
        date: Date,
        uptimeNanoseconds: UInt64,
        intervalNanoseconds: UInt64?,
        cpu: CPUSample?,
        memory: MemorySample?,
        processes: [ProcessSample],
        started: [ProcessIdentity],
        exited: [ProcessIdentity],
        overhead: CollectionOverhead,
        issues: [CollectionIssue],
        network: NetworkSample? = nil
    ) {
        self.sequence = sequence
        self.date = date
        self.uptimeNanoseconds = uptimeNanoseconds
        self.intervalNanoseconds = intervalNanoseconds
        self.cpu = cpu
        self.memory = memory
        self.network = network
        self.processes = processes
        self.started = started
        self.exited = exited
        self.overhead = overhead
        self.issues = issues
    }
}

public struct CollectionOverhead: Sendable, Hashable, Codable {
    public var wallNanoseconds: UInt64
    /// CPU time of the collecting thread.
    public var cpuNanoseconds: UInt64

    public init(wallNanoseconds: UInt64, cpuNanoseconds: UInt64) {
        self.wallNanoseconds = wallNanoseconds
        self.cpuNanoseconds = cpuNanoseconds
    }
}

public struct CollectionIssue: Sendable, Hashable, Codable {
    public enum Subsystem: String, Sendable, Hashable, Codable, CaseIterable {
        case cpu, memory, network, processes
    }

    public var subsystem: Subsystem
    public var message: String

    public init(subsystem: Subsystem, message: String) {
        self.subsystem = subsystem
        self.message = message
    }
}
