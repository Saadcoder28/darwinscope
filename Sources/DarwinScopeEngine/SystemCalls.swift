import Darwin

/// A system call that failed, with the code it returned.
struct SystemCallError: Error, CustomStringConvertible {
    enum Code: Equatable {
        case errno(Int32)
        case mach(kern_return_t)
    }

    var call: String
    var code: Code

    var description: String {
        switch code {
        case .errno(let value): "\(call): \(String(cString: strerror(value)))"
        case .mach(let value): "\(call): \(String(cString: mach_error_string(value)))"
        }
    }
}

enum Sysctl {
    /// Reads a 4- or 8-byte integer.
    static func integer(_ name: String) throws -> Int {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else {
            throw SystemCallError(call: "sysctl \(name)", code: .errno(errno))
        }
        // A 4-byte result fills only the low half on little-endian Apple Silicon.
        return size == MemoryLayout<Int32>.size ? Int(Int32(truncatingIfNeeded: value)) : Int(value)
    }

    static func string(_ name: String) throws -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0 else {
            throw SystemCallError(call: "sysctl \(name)", code: .errno(errno))
        }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else {
            throw SystemCallError(call: "sysctl \(name)", code: .errno(errno))
        }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
}

/// Converts Mach ticks, the unit of per-process CPU time, to nanoseconds. On Apple Silicon a
/// tick is about 41.7 ns, so treating ticks as nanoseconds under-reports CPU use 41 times.
struct MachTimebase: Sendable {
    var numerator: UInt32
    var denominator: UInt32

    static let system: MachTimebase = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return MachTimebase(numerator: info.numer, denominator: info.denom)
    }()

    func nanoseconds(ticks: UInt64) -> UInt64 {
        // Full-width arithmetic: ticks * 125 overflows 64 bits for very large counters.
        let product = ticks.multipliedFullWidth(by: UInt64(numerator))
        let divisor = UInt64(denominator)
        guard product.high < divisor else { return .max }
        return divisor.dividingFullWidth(product).quotient
    }

    /// For waits, not for counters: overflows after centuries.
    func ticks(nanoseconds: UInt64) -> UInt64 { nanoseconds * UInt64(denominator) / UInt64(numerator) }
}

public enum Clock {
    /// Monotonic time that stops during system sleep.
    static func uptimeNanoseconds() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
    static func threadCPUNanoseconds() -> UInt64 { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }

    /// Blocks the thread until the given uptime. Returns at once if that has passed. macOS may end
    /// the wait up to 10 ms late to save power; see `PreciseTimer`.
    public static func wait(until uptimeNanoseconds: UInt64) {
        let remaining = uptimeNanoseconds.subtractingReportingOverflow(self.uptimeNanoseconds())
        guard !remaining.overflow else { return }
        mach_wait_until(mach_absolute_time() + MachTimebase.system.ticks(nanoseconds: remaining.partialValue))
    }
}

/// The host port. `mach_host_self()` adds a port reference on every call, so take it once.
let hostPort: host_t = mach_host_self()
