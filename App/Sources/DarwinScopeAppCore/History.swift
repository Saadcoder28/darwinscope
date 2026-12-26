import DarwinScopeTelemetry
import Foundation

/// The part of a snapshot that system charts need. Snapshots hold every process, so keeping
/// an hour of whole snapshots would cost far more memory than keeping these.
public struct SystemPoint: Sendable, Hashable, Identifiable {
    public var id: Int
    public var date: Date
    /// Changes wherever data is missing, so that charts break the line instead of drawing
    /// a value nobody measured.
    public var segment: Int
    public var cpuUser: Double?
    public var cpuSystem: Double?
    public var cpuBusy: Double?
    public var memoryUsedBytes: UInt64?
    public var swapUsedBytes: UInt64?
    public var pressure: MemoryPressure?
    /// Over all adapters, see `NetworkSample`.
    public var receivedBytesPerSecond: Double?
    public var sentBytesPerSecond: Double?
    /// Collector CPU time divided by the interval: 0.01 is 1% of one core.
    public var overheadFraction: Double?

    init(id: Int, segment: Int, snapshot: TelemetrySnapshot) {
        self.id = id
        self.segment = segment
        date = snapshot.date
        if let load = snapshot.cpu?.total {
            cpuUser = load.user + load.nice
            cpuSystem = load.system
            cpuBusy = load.busy
        }
        memoryUsedBytes = snapshot.memory?.usedBytes
        swapUsedBytes = snapshot.memory?.swapUsedBytes
        pressure = snapshot.memory?.pressure
        receivedBytesPerSecond = snapshot.network?.receivedBytesPerSecond
        sentBytesPerSecond = snapshot.network?.sentBytesPerSecond
        if let interval = snapshot.intervalNanoseconds, interval > 0 {
            overheadFraction = Double(snapshot.overhead.cpuNanoseconds) / Double(interval)
        }
    }
}

public struct ProcessPoint: Sendable, Hashable, Identifiable {
    public var id: Int
    public var date: Date
    public var segment: Int
    public var cpuUsage: Double?
    public var footprintBytes: UInt64?
}

/// Bounded history of the system and of every process that is still alive.
public struct TelemetryHistory: Sendable {
    public private(set) var system: RingBuffer<SystemPoint>
    private var processes: [ProcessIdentity: RingBuffer<ProcessPoint>] = [:]
    private let processCapacity: Int
    private var nextID = 0
    private var segment = 0
    private var lastSequence: UInt64?

    public init(systemCapacity: Int = 3600, processCapacity: Int = 300) {
        system = RingBuffer(capacity: systemCapacity)
        self.processCapacity = processCapacity
    }

    public var trackedProcessCount: Int { processes.count }

    public func points(for process: ProcessIdentity) -> [ProcessPoint] {
        processes[process]?.elements ?? []
    }

    /// Marks a deliberate stop, such as a pause. The next point starts a new segment.
    public mutating func markGap() {
        lastSequence = nil
        if !system.isEmpty { segment += 1 }
    }

    /// Histories of processes missing from the snapshot are dropped, except `keeping`.
    /// Presence decides, not `snapshot.exited`, because a dropped snapshot loses its events.
    public mutating func append(_ snapshot: TelemetrySnapshot, keeping: ProcessIdentity? = nil) {
        if let lastSequence, snapshot.sequence != lastSequence + 1 || sleptBefore(snapshot) { segment += 1 }
        lastSequence = snapshot.sequence
        let id = nextID
        nextID += 1
        system.append(SystemPoint(id: id, segment: segment, snapshot: snapshot))

        var alive: [ProcessIdentity: RingBuffer<ProcessPoint>] = [:]
        alive.reserveCapacity(snapshot.processes.count + 1)
        for process in snapshot.processes {
            // Moved out rather than copied, so appending does not duplicate the storage.
            var buffer = processes.removeValue(forKey: process.identity)
                ?? RingBuffer(capacity: processCapacity)
            let metrics = process.metrics.value
            buffer.append(ProcessPoint(
                id: id,
                date: snapshot.date,
                segment: segment,
                cpuUsage: metrics?.cpuUsage,
                footprintBytes: metrics?.physicalFootprintBytes
            ))
            alive[process.identity] = buffer
        }
        if let keeping, alive[keeping] == nil, let buffer = processes[keeping] {
            alive[keeping] = buffer
        }
        processes = alive
    }

    /// Sampling stops while the Mac sleeps, but the sequence continues. The measured interval
    /// excludes sleep and the date does not, so a clear difference means time is missing.
    private func sleptBefore(_ snapshot: TelemetrySnapshot) -> Bool {
        guard let last = system.last, let interval = snapshot.intervalNanoseconds else { return false }
        return snapshot.date.timeIntervalSince(last.date) - Double(interval) / 1e9 > 2
    }
}
