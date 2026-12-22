/// Static facts about the machine being observed.
public struct HostInfo: Sendable, Hashable, Codable {
    /// Hardware model identifier, as reported by `hw.model`.
    public var modelIdentifier: String
    /// Marketing name of the chip, for example "Apple M6".
    public var chipName: String
    public var osVersion: String
    public var physicalMemoryBytes: UInt64
    public var pageSizeBytes: UInt64
    /// Core clusters, fastest first. The number varies by chip (two on most Apple Silicon,
    /// three on some), so never assume exactly "performance" and "efficiency".
    public var clusters: [CoreCluster]

    public init(
        modelIdentifier: String,
        chipName: String,
        osVersion: String,
        physicalMemoryBytes: UInt64,
        pageSizeBytes: UInt64,
        clusters: [CoreCluster]
    ) {
        self.modelIdentifier = modelIdentifier
        self.chipName = chipName
        self.osVersion = osVersion
        self.physicalMemoryBytes = physicalMemoryBytes
        self.pageSizeBytes = pageSizeBytes
        self.clusters = clusters
    }

    public var logicalCoreCount: Int { clusters.reduce(0) { $0 + $1.logicalCoreCount } }
}

/// A group of identical cores (a `hw.perflevelN` entry).
public struct CoreCluster: Sendable, Hashable, Codable, Identifiable {
    /// Performance level. 0 is the fastest.
    public var level: Int
    /// The system's own name for the level, for example "Performance".
    public var name: String
    public var logicalCoreCount: Int

    public var id: Int { level }

    public init(level: Int, name: String, logicalCoreCount: Int) {
        self.level = level
        self.name = name
        self.logicalCoreCount = logicalCoreCount
    }
}
