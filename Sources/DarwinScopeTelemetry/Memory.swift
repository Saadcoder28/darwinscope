/// Kernel memory pressure level.
public enum MemoryPressure: String, Sendable, Hashable, Codable, CaseIterable {
    case normal, warning, critical
}

/// System memory at one instant. All sizes are bytes.
public struct MemorySample: Sendable, Hashable, Codable {
    public var physicalBytes: UInt64
    public var freeBytes: UInt64
    public var activeBytes: UInt64
    public var inactiveBytes: UInt64
    public var wiredBytes: UInt64
    /// Physical memory occupied by the compressor, not the size of the data it holds.
    public var compressorBytes: UInt64
    /// Anonymous (not file-backed) memory, including purgeable memory.
    public var anonymousBytes: UInt64
    public var purgeableBytes: UInt64
    public var fileBackedBytes: UInt64
    public var swapUsedBytes: UInt64
    public var swapTotalBytes: UInt64
    /// Nil when the kernel's level could not be read or was not recognised.
    public var pressure: MemoryPressure?

    public init(
        physicalBytes: UInt64,
        freeBytes: UInt64,
        activeBytes: UInt64,
        inactiveBytes: UInt64,
        wiredBytes: UInt64,
        compressorBytes: UInt64,
        anonymousBytes: UInt64,
        purgeableBytes: UInt64,
        fileBackedBytes: UInt64,
        swapUsedBytes: UInt64,
        swapTotalBytes: UInt64,
        pressure: MemoryPressure?
    ) {
        self.physicalBytes = physicalBytes
        self.freeBytes = freeBytes
        self.activeBytes = activeBytes
        self.inactiveBytes = inactiveBytes
        self.wiredBytes = wiredBytes
        self.compressorBytes = compressorBytes
        self.anonymousBytes = anonymousBytes
        self.purgeableBytes = purgeableBytes
        self.fileBackedBytes = fileBackedBytes
        self.swapUsedBytes = swapUsedBytes
        self.swapTotalBytes = swapTotalBytes
        self.pressure = pressure
    }

    /// Anonymous memory that cannot simply be discarded.
    public var appBytes: UInt64 {
        anonymousBytes > purgeableBytes ? anonymousBytes - purgeableBytes : 0
    }

    /// App + wired + compressor. An approximation of Activity Monitor's "Memory Used",
    /// whose exact formula Apple does not document.
    public var usedBytes: UInt64 { appBytes + wiredBytes + compressorBytes }
}
