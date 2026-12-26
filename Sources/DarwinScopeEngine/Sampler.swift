import DarwinScopeTelemetry
import Foundation

/// Takes snapshots one after another and holds the state needed to turn counters into rates.
/// Not Sendable: each sampling session owns one.
struct Sampler {
    /// Shortest useful time between CPU readings: the kernel counts in 10 ms ticks, so 250 ms
    /// gives steps of 4 percentage points per core.
    static let cpuRefreshNanoseconds: UInt64 = 250_000_000
    /// The kernel answers memory queries from a cache when asked too often. Slightly under a
    /// second so that timer jitter at a 1 s interval does not skip every other reading.
    static let memoryRefreshNanoseconds: UInt64 = 900_000_000

    private let host: HostInfo
    private var cpuCollector: CPUCollector
    private var networkCollector = NetworkCollector()
    private var processCollector = ProcessCollector()
    private var sequence: UInt64 = 0
    private var previousUptime: UInt64?
    private var cpu = Cached<CPUSample>(refresh: cpuRefreshNanoseconds)
    private var memory = Cached<MemorySample>(refresh: memoryRefreshNanoseconds)

    init(host: HostInfo) {
        self.host = host
        cpuCollector = CPUCollector(clusters: host.clusters)
    }

    mutating func collect() -> TelemetrySnapshot {
        let uptime = Clock.uptimeNanoseconds()
        let cpuStart = Clock.threadCPUNanoseconds()
        let date = Date()
        var issues: [CollectionIssue] = []

        // One failing part is reported and must not cost the rest of the snapshot.
        func attempt<T>(_ subsystem: CollectionIssue.Subsystem, _ body: () throws -> T?) -> T? {
            do {
                return try body()
            } catch {
                issues.append(CollectionIssue(subsystem: subsystem, message: String(describing: error)))
                return nil
            }
        }

        if cpu.isDue(at: uptime) {
            cpu.store(attempt(.cpu) { try cpuCollector.collect() }, at: uptime)
        }
        if memory.isDue(at: uptime) {
            memory.store(attempt(.memory) { try MemoryCollector.collect(host: host) }, at: uptime)
        }
        let network = attempt(.network) { try networkCollector.collect() }
        let processes = attempt(.processes) { try processCollector.collect() }

        defer {
            sequence += 1
            previousUptime = uptime
        }
        return TelemetrySnapshot(
            sequence: sequence,
            date: date,
            uptimeNanoseconds: uptime,
            intervalNanoseconds: previousUptime.map { uptime - $0 },
            cpu: cpu.value,
            memory: memory.value,
            processes: processes?.processes ?? [],
            started: processes?.started ?? [],
            exited: processes?.exited ?? [],
            overhead: CollectionOverhead(
                wallNanoseconds: Clock.uptimeNanoseconds() - uptime,
                cpuNanoseconds: Clock.threadCPUNanoseconds() - cpuStart
            ),
            issues: issues,
            network: network
        )
    }
}

/// A reading that is repeated until it is old enough to be worth taking again.
struct Cached<Value> {
    let refresh: UInt64
    private(set) var value: Value?
    private var storedAt: UInt64?

    init(refresh: UInt64) { self.refresh = refresh }

    func isDue(at uptime: UInt64) -> Bool {
        guard let storedAt else { return true }
        return uptime - storedAt >= refresh
    }

    mutating func store(_ value: Value?, at uptime: UInt64) {
        self.value = value
        storedAt = uptime
    }
}
