import Darwin
import Foundation
import IOKit.ps

/// CPU time used by the whole system. Totals only, never by process.
struct SystemLoad {
    private var busy: UInt32 = 0, idle: UInt32 = 0

    init() { (busy, idle) = Self.ticks() }

    /// Share of all cores in use since the last call, 0 to 1.
    mutating func next() -> Double {
        let now = Self.ticks()
        defer { (busy, idle) = now }
        // The counters are 32 bits wide and wrap around.
        let used = Double(now.busy &- busy), unused = Double(now.idle &- idle)
        return used + unused == 0 ? 0 : used / (used + unused)
    }

    private static func ticks() -> (busy: UInt32, idle: UInt32) {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        _ = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        // User, system, idle, nice.
        return (info.cpu_ticks.0 &+ info.cpu_ticks.1 &+ info.cpu_ticks.3, info.cpu_ticks.2)
    }
}

public enum MachineState {
    public static var isOnMainsPower: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return false }
        return IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? == kIOPMACPowerKey
    }

    public static var isThermallyNominal: Bool { ProcessInfo.processInfo.thermalState == .nominal }

    /// 1 is normal, 2 warning and 4 critical. Nil when it cannot be read.
    static var memoryPressureLevel: Int32? {
        var level: Int32 = 0
        return read("kern.memorystatus_vm_pressure_level", into: &level) ? level : nil
    }

    static var swapUsedBytes: UInt64? {
        var usage = xsw_usage()
        return read("vm.swapusage", into: &usage) ? usage.xsu_used : nil
    }

    private static func read<T: BitwiseCopyable>(_ name: String, into value: inout T) -> Bool {
        var size = MemoryLayout<T>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 && size == MemoryLayout<T>.size
    }

    /// Physical memory of this process.
    static var footprintBytes: UInt64 {
        var info = rusage_info_v0()
        _ = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V0, $0)
            }
        }
        return info.ri_phys_footprint
    }
}

public enum QuietError: Error, CustomStringConvertible {
    case power, notQuiet([Double])

    public var description: String {
        switch self {
        case .power: "The Mac is not on mains power, or Low Power Mode is on."
        case .notQuiet(let readings):
            "The Mac did not become quiet within 10 minutes. Last CPU readings: "
                + readings.suffix(6).map { String(format: "%.1f%%", 100 * $0) }.joined(separator: " ")
        }
    }
}

/// The wait before every run, section 7: a nominal thermal state, and system CPU below 5% for 30 s.
public struct QuietCheck {
    static let limit = 0.05, readings = 6, interval = 5.0, patience = 600.0

    /// Whether the latest readings, one per 5 s, are enough to start.
    static func isQuiet(_ loads: [Double]) -> Bool {
        loads.count >= readings && loads.suffix(readings).allSatisfy { $0 < limit }
    }

    /// - Returns: the readings it took, or an error when the session has to stop.
    public static func wait() throws(QuietError) -> [Double] {
        var load = SystemLoad(), loads: [Double] = []
        repeat {
            guard MachineState.isOnMainsPower, !ProcessInfo.processInfo.isLowPowerModeEnabled else { throw .power }
            Thread.sleep(forTimeInterval: interval)
            loads.append(load.next())
            if isQuiet(loads), MachineState.isThermallyNominal { return loads }
        } while Double(loads.count) * interval < patience
        throw .notQuiet(loads)
    }
}

/// One reading per second during a run, on a thread of its own so that the profiler's CPU time
/// does not include it.
final class Monitor: @unchecked Sendable {
    struct Reading: Sendable, Hashable, Codable {
        var uptimeNanoseconds: UInt64
        /// Share of all cores in use, including the target and the profiler.
        var systemLoad: Double
        var isThermallyNominal: Bool
        /// Memory of the process that runs the profiler.
        var footprintBytes: UInt64
        /// Of the whole system. They decide nothing. Missing in runs recorded before they were added.
        var memoryPressureLevel: Int32?
        var swapUsedBytes: UInt64?
    }

    private let writer: LineWriter<Reading>
    private let lock = NSLock()
    private var isStopped = false

    init(_ file: URL) throws {
        writer = try LineWriter(file)
        Thread.detachNewThread { [self] in
            var load = SystemLoad()
            repeat {
                Thread.sleep(forTimeInterval: 1)
            } while autoreleasepool {
                let reading = Reading(
                    uptimeNanoseconds: clock_gettime_nsec_np(CLOCK_UPTIME_RAW), systemLoad: load.next(),
                    isThermallyNominal: MachineState.isThermallyNominal, footprintBytes: MachineState.footprintBytes,
                    memoryPressureLevel: MachineState.memoryPressureLevel, swapUsedBytes: MachineState.swapUsedBytes
                )
                return lock.withLock {
                    if !isStopped { writer.append(reading) }
                    return !isStopped
                }
            }
        }
    }

    /// Returns once every reading is in the file.
    func stop() throws {
        lock.withLock { isStopped = true }
        try writer.finish()
    }
}
