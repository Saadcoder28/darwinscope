import Darwin

/// Reads process CPU counters as cheaply as the kernel allows, for the experiments.
public enum CounterReader {
    public struct Reading: Sendable, Hashable, Codable {
        public var uptimeNanoseconds: UInt64
        /// Since the process started. The kernel updates it late, by up to about 11 ms.
        public var cpuNanoseconds: UInt64
    }

    /// Nil if the process is gone or belongs to someone else.
    public static func read(pid: Int32) -> Reading? {
        guard case .success(let usage) = ProcessTable.usage(pid: pid) else { return nil }
        return Reading(uptimeNanoseconds: usage.uptimeNanoseconds, cpuNanoseconds: usage.counters.cpuTimeNanoseconds)
    }

    /// The processes whose counters this process may read right now. Numbers only.
    public static func readableProcesses() throws -> [Int32] {
        try ProcessTable.all().map(\.identity.pid).filter { read(pid: $0) != nil }
    }
}
