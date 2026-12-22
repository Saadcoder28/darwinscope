/// Identifies one process for its whole life. PIDs are reused, so the PID alone is not enough.
public struct ProcessIdentity: Sendable, Hashable, Codable {
    public var pid: Int32
    /// Start time in microseconds since the Unix epoch, as recorded by the kernel.
    public var startTimeMicroseconds: UInt64

    public init(pid: Int32, startTimeMicroseconds: UInt64) {
        self.pid = pid
        self.startTimeMicroseconds = startTimeMicroseconds
    }
}

public struct ProcessSample: Sendable, Hashable, Codable, Identifiable {
    public var identity: ProcessIdentity
    public var parentPID: Int32
    public var userID: UInt32
    public var name: String
    /// Nil when the system does not report a path.
    public var executablePath: String?
    public var metrics: ProcessMetricsResult

    public var id: ProcessIdentity { identity }

    public init(
        identity: ProcessIdentity,
        parentPID: Int32,
        userID: UInt32,
        name: String,
        executablePath: String?,
        metrics: ProcessMetricsResult
    ) {
        self.identity = identity
        self.parentPID = parentPID
        self.userID = userID
        self.name = name
        self.executablePath = executablePath
        self.metrics = metrics
    }
}

/// Resource figures, or the reason there are none. Show the reason; do not show zero.
public enum ProcessMetricsResult: Sendable, Hashable, Codable {
    case available(ProcessMetrics)
    /// The kernel refused. Normal for processes of other users when not running as root.
    case restricted
    /// The process exited between being listed and being measured.
    case exited
    /// Any other failure, with its `errno`.
    case failed(errno: Int32)

    public var value: ProcessMetrics? {
        if case .available(let metrics) = self { metrics } else { nil }
    }
}

public struct ProcessMetrics: Sendable, Hashable, Codable {
    /// Cores in use over the interval: 1.0 is one core fully busy, and a multithreaded process
    /// can exceed 1. Nil the first time a process is seen, because a rate needs two samples.
    public var cpuUsage: Double?
    public var diskReadBytesPerSecond: Double?
    public var diskWriteBytesPerSecond: Double?
    /// Average power attributed to the process over the interval, in watts. Kernel estimate.
    public var powerWatts: Double?

    /// User plus system time since the process started.
    public var cpuTimeNanoseconds: UInt64
    /// The figure Activity Monitor shows as "Memory".
    public var physicalFootprintBytes: UInt64
    public var residentBytes: UInt64
    public var diskReadBytes: UInt64
    public var diskWrittenBytes: UInt64
    /// Zero when the hardware or a virtual machine does not count them.
    public var instructions: UInt64
    public var cycles: UInt64

    public init(
        cpuUsage: Double?,
        diskReadBytesPerSecond: Double?,
        diskWriteBytesPerSecond: Double?,
        powerWatts: Double?,
        cpuTimeNanoseconds: UInt64,
        physicalFootprintBytes: UInt64,
        residentBytes: UInt64,
        diskReadBytes: UInt64,
        diskWrittenBytes: UInt64,
        instructions: UInt64,
        cycles: UInt64
    ) {
        self.cpuUsage = cpuUsage
        self.diskReadBytesPerSecond = diskReadBytesPerSecond
        self.diskWriteBytesPerSecond = diskWriteBytesPerSecond
        self.powerWatts = powerWatts
        self.cpuTimeNanoseconds = cpuTimeNanoseconds
        self.physicalFootprintBytes = physicalFootprintBytes
        self.residentBytes = residentBytes
        self.diskReadBytes = diskReadBytes
        self.diskWrittenBytes = diskWrittenBytes
        self.instructions = instructions
        self.cycles = cycles
    }
}

/// On-demand inspection of a single process. Too costly to collect for every process.
public struct ProcessDetail: Sendable, Hashable, Codable {
    public var identity: ProcessIdentity
    public var virtualBytes: UInt64
    public var threads: [ThreadSample]

    public init(identity: ProcessIdentity, virtualBytes: UInt64, threads: [ThreadSample]) {
        self.identity = identity
        self.virtualBytes = virtualBytes
        self.threads = threads
    }
}

public struct ThreadSample: Sendable, Hashable, Codable, Identifiable {
    public enum State: String, Sendable, Hashable, Codable, CaseIterable {
        case running, stopped, waiting, uninterruptible, halted, unknown
    }

    /// Unique among the process's current threads. It can be reused after a thread ends.
    public var id: UInt64
    /// Nil when the thread was never named.
    public var name: String?
    public var state: State
    public var userTimeNanoseconds: UInt64
    public var systemTimeNanoseconds: UInt64
    public var priority: Int

    public init(
        id: UInt64,
        name: String?,
        state: State,
        userTimeNanoseconds: UInt64,
        systemTimeNanoseconds: UInt64,
        priority: Int
    ) {
        self.id = id
        self.name = name
        self.state = state
        self.userTimeNanoseconds = userTimeNanoseconds
        self.systemTimeNanoseconds = systemTimeNanoseconds
        self.priority = priority
    }
}
