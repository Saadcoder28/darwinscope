import DarwinScopeTelemetry
import Foundation
import IOKit

enum HostReader {
    static func read() -> HostInfo {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return HostInfo(
            modelIdentifier: (try? Sysctl.string("hw.model")) ?? "Unknown",
            chipName: (try? Sysctl.string("machdep.cpu.brand_string")) ?? "Unknown",
            osVersion: "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
            physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
            pageSizeBytes: UInt64(getpagesize()),
            clusters: clusters()
        )
    }

    private static func clusters() -> [CoreCluster] {
        let levels = (try? Sysctl.integer("hw.nperflevels")) ?? 0
        let found = (0..<levels).compactMap { level -> CoreCluster? in
            guard let count = try? Sysctl.integer("hw.perflevel\(level).logicalcpu") else { return nil }
            let name = (try? Sysctl.string("hw.perflevel\(level).name")) ?? "Level \(level)"
            return CoreCluster(level: level, name: name, logicalCoreCount: count)
        }
        if !found.isEmpty { return found }
        // Virtual machines may not report performance levels.
        let count = (try? Sysctl.integer("hw.logicalcpu")) ?? 1
        return [CoreCluster(level: 0, name: "CPU", logicalCoreCount: count)]
    }
}

/// Which cluster each core index belongs to.
enum CoreMap {
    /// Kernel core indices do not follow `hw.perflevel` order: on the M6, index 0 is an
    /// efficiency core. The device tree does say, but its keys are undocumented, so the answer
    /// is used only when it agrees with the documented core counts.
    static func read(clusters: [CoreCluster]) -> [Int: Int] {
        levels(coreTypes: deviceTreeCoreTypes(), clusters: clusters)
    }

    /// Letters seen in the device tree, fastest first. On a chip with three levels "M" is the
    /// middle one, although the system calls that level "Performance".
    private static let speedOrder = ["P", "M", "E"]

    static func levels(coreTypes: [Int: String], clusters: [CoreCluster]) -> [Int: Int] {
        if clusters.count == 1 {
            return Dictionary(uniqueKeysWithValues: (0..<clusters[0].logicalCoreCount).map { ($0, clusters[0].level) })
        }
        let present = speedOrder.filter { coreTypes.values.contains($0) }
        let sorted = clusters.sorted { $0.level < $1.level }
        guard present.count == Set(coreTypes.values).count, present.count == sorted.count else { return [:] }
        var levelOfType: [String: Int] = [:]
        for (type, cluster) in zip(present, sorted) {
            guard coreTypes.values.count(where: { $0 == type }) == cluster.logicalCoreCount else { return [:] }
            levelOfType[type] = cluster.level
        }
        return coreTypes.compactMapValues { levelOfType[$0] }
    }

    private static func deviceTreeCoreTypes() -> [Int: String] {
        let cpus = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard cpus != 0 else { return [:] }
        defer { IOObjectRelease(cpus) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(cpus, "IODeviceTree", &iterator) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(iterator) }

        var types: [Int: String] = [:]
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            guard let index = property("logical-cpu-id") as? Int, let type = property("cluster-type") as? Data else {
                continue
            }
            types[index] = String(decoding: type.prefix { $0 != 0 }, as: UTF8.self)
        }
        return types
    }
}
