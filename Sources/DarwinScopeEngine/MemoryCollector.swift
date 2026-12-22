import Darwin
import DarwinScopeTelemetry

enum MemoryCollector {
    static func collect(host: HostInfo) throws -> MemorySample {
        let statistics = try readStatistics()
        let swap = try readSwap()
        func bytes(_ pages: natural_t) -> UInt64 { UInt64(pages) * host.pageSizeBytes }
        return MemorySample(
            physicalBytes: host.physicalMemoryBytes,
            freeBytes: bytes(statistics.free_count),
            activeBytes: bytes(statistics.active_count),
            inactiveBytes: bytes(statistics.inactive_count),
            wiredBytes: bytes(statistics.wire_count),
            compressorBytes: bytes(statistics.compressor_page_count),
            anonymousBytes: bytes(statistics.internal_page_count),
            purgeableBytes: bytes(statistics.purgeable_count),
            fileBackedBytes: bytes(statistics.external_page_count),
            swapUsedBytes: swap.xsu_used,
            swapTotalBytes: swap.xsu_total,
            pressure: (try? Sysctl.integer("kern.memorystatus_vm_pressure_level")).flatMap(pressure(level:))
        )
    }

    /// The sysctl uses the dispatch memory-pressure values, which are flags and not 1, 2, 3.
    static func pressure(level: Int) -> MemoryPressure? {
        switch level {
        case 1: .normal
        case 2: .warning
        case 4: .critical
        default: nil
        }
    }

    private static func readStatistics() throws -> vm_statistics64 {
        var statistics = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &statistics) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(hostPort, HOST_VM_INFO64, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else {
            throw SystemCallError(call: "host_statistics64", code: .mach(status))
        }
        return statistics
    }

    private static func readSwap() throws -> xsw_usage {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else {
            throw SystemCallError(call: "sysctl vm.swapusage", code: .errno(errno))
        }
        return usage
    }
}
