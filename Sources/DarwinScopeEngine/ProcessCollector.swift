import Darwin
import DarwinScopeTelemetry

/// Cumulative counters of one process at one instant.
struct ProcessCounters: Equatable {
    var uptimeNanoseconds: UInt64
    var cpuTimeNanoseconds: UInt64
    var diskReadBytes: UInt64
    var diskWrittenBytes: UInt64
    var energyNanojoules: UInt64
}

struct ProcessRates: Equatable {
    var cpuUsage: Double
    var diskReadBytesPerSecond: Double
    var diskWriteBytesPerSecond: Double
    var powerWatts: Double

    /// Nil when no time passed between the readings, or when a counter went backwards: the
    /// rate is then unknown, and zero would be a false reading.
    init?(from previous: ProcessCounters, to current: ProcessCounters) {
        guard current.uptimeNanoseconds > previous.uptimeNanoseconds,
              current.cpuTimeNanoseconds >= previous.cpuTimeNanoseconds,
              current.diskReadBytes >= previous.diskReadBytes,
              current.diskWrittenBytes >= previous.diskWrittenBytes,
              current.energyNanojoules >= previous.energyNanojoules
        else { return nil }
        let elapsed = Double(current.uptimeNanoseconds - previous.uptimeNanoseconds)
        func delta(_ counter: KeyPath<ProcessCounters, UInt64>) -> Double {
            Double(current[keyPath: counter] - previous[keyPath: counter])
        }
        cpuUsage = delta(\.cpuTimeNanoseconds) / elapsed
        diskReadBytesPerSecond = delta(\.diskReadBytes) / elapsed * 1e9
        diskWriteBytesPerSecond = delta(\.diskWrittenBytes) / elapsed * 1e9
        // Nanojoules per nanosecond are watts.
        powerWatts = delta(\.energyNanojoules) / elapsed
    }
}

/// Lists all processes and measures the ones the kernel allows.
struct ProcessCollector {
    struct Result {
        var processes: [ProcessSample]
        var started: [ProcessIdentity]
        var exited: [ProcessIdentity]
    }

    /// What is remembered about a process between calls.
    private struct Record {
        /// The kernel's short name. It changes when a process calls exec, which keeps the PID and
        /// start time but replaces the program, so it tells when the path must be read again.
        var command: String
        var path: String?
        /// Derived from the two above; kept so that it is not rebuilt on every collection.
        var name: String
        var counters: ProcessCounters?
    }

    private var records: [ProcessIdentity: Record] = [:]
    private var isFirst = true

    mutating func collect() throws -> Result {
        let entries = try ProcessTable.all()
        var next: [ProcessIdentity: Record] = [:]
        next.reserveCapacity(entries.count)
        var result = Result(processes: [], started: [], exited: [])
        result.processes.reserveCapacity(entries.count)

        for entry in entries {
            let known = records[entry.identity]
            var record: Record
            if let known, known.command == entry.command {
                record = known
            } else {
                let path = ProcessTable.path(pid: entry.identity.pid)
                record = Record(
                    command: entry.command,
                    path: path,
                    name: ProcessTable.name(command: entry.command, path: path),
                    counters: known?.counters
                )
            }

            let metrics: ProcessMetricsResult
            switch ProcessTable.usage(pid: entry.identity.pid) {
            case .success(let usage):
                let counters = usage.counters
                metrics = .available(usage.metrics(rates: record.counters.flatMap { ProcessRates(from: $0, to: counters) }))
                record.counters = counters
            case .failure(let error):
                metrics = error.result
                record.counters = nil
            }

            if known == nil, !isFirst { result.started.append(entry.identity) }
            next[entry.identity] = record
            result.processes.append(ProcessSample(
                identity: entry.identity,
                parentPID: entry.parentPID,
                userID: entry.userID,
                name: record.name,
                executablePath: record.path,
                metrics: metrics
            ))
        }
        result.exited = records.keys.filter { next[$0] == nil }
        // Replacing the dictionary forgets exited processes, so memory stays bounded.
        records = next
        isFirst = false
        return result
    }
}

/// The libproc and sysctl calls behind process collection.
enum ProcessTable {
    struct Entry {
        var identity: ProcessIdentity
        var parentPID: Int32
        var userID: UInt32
        /// At most 16 bytes; longer names are cut by the kernel.
        var command: String
    }

    struct UsageError: Error {
        var code: Int32

        var result: ProcessMetricsResult {
            switch code {
            case EPERM: .restricted
            case ESRCH: .exited
            default: .failed(errno: code)
            }
        }
    }

    struct Usage {
        var info: rusage_info_v6
        var uptimeNanoseconds: UInt64

        var counters: ProcessCounters {
            ProcessCounters(
                uptimeNanoseconds: uptimeNanoseconds,
                cpuTimeNanoseconds: MachTimebase.system.nanoseconds(ticks: info.ri_user_time &+ info.ri_system_time),
                diskReadBytes: info.ri_diskio_bytesread,
                diskWrittenBytes: info.ri_diskio_byteswritten,
                energyNanojoules: info.ri_energy_nj
            )
        }

        func metrics(rates: ProcessRates?) -> ProcessMetrics {
            let counters = counters
            return ProcessMetrics(
                cpuUsage: rates?.cpuUsage,
                diskReadBytesPerSecond: rates?.diskReadBytesPerSecond,
                diskWriteBytesPerSecond: rates?.diskWriteBytesPerSecond,
                powerWatts: rates?.powerWatts,
                cpuTimeNanoseconds: counters.cpuTimeNanoseconds,
                physicalFootprintBytes: info.ri_phys_footprint,
                residentBytes: info.ri_resident_size,
                diskReadBytes: counters.diskReadBytes,
                diskWrittenBytes: counters.diskWrittenBytes,
                instructions: info.ri_instructions,
                cycles: info.ri_cycles
            )
        }
    }

    static func all() throws -> [Entry] { try entries([CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]) }

    static func entry(pid: Int32) throws -> Entry? {
        try entries([CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]).first
    }

    private static func entries(_ name: [Int32]) throws -> [Entry] {
        var mib = name
        let stride = MemoryLayout<kinfo_proc>.stride
        // Processes can appear between asking for the size and reading, so leave room and retry.
        for _ in 0..<5 {
            var size = 0
            guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0 else {
                throw SystemCallError(call: "sysctl KERN_PROC", code: .errno(errno))
            }
            let capacity = size / stride + 32
            var status: Int32 = 0
            var code: Int32 = 0
            let list = [Entry](unsafeUninitializedCapacity: capacity) { output, count in
                withUnsafeTemporaryAllocation(of: kinfo_proc.self, capacity: capacity) { buffer in
                    size = capacity * stride
                    status = sysctl(&mib, u_int(mib.count), buffer.baseAddress, &size, nil, 0)
                    code = errno
                    guard status == 0 else { return }
                    for index in 0..<(size / stride) {
                        output.initializeElement(at: index, to: Entry(buffer[index]))
                    }
                    count = size / stride
                }
            }
            if status == 0 { return list }
            guard code == ENOMEM else { throw SystemCallError(call: "sysctl KERN_PROC", code: .errno(code)) }
        }
        throw SystemCallError(call: "sysctl KERN_PROC", code: .errno(ENOMEM))
    }

    static func usage(pid: Int32) -> Result<Usage, UsageError> {
        var info = rusage_info_v6()
        let before = Clock.uptimeNanoseconds()
        let status = withUnsafeMutablePointer(to: &info) {
            // The parameter is declared as a pointer to a pointer, but the call takes the struct.
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
            }
        }
        guard status == 0 else { return .failure(UsageError(code: errno)) }
        return .success(Usage(info: info, uptimeNanoseconds: before))
    }

    static func path(pid: Int32) -> String? {
        // PROC_PIDPATHINFO_MAXSIZE, a macro that Swift does not import.
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 4 * Int(MAXPATHLEN)) { buffer in
            let length = proc_pidpath(pid, buffer.baseAddress, UInt32(buffer.count))
            guard length > 0 else { return nil }
            return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
        }
    }

    /// The executable's file name, which unlike the kernel's command is not cut at 16 bytes.
    static func name(command: String, path: String?) -> String {
        guard let file = path?.split(separator: "/").last else { return command }
        return String(file)
    }
}

extension ProcessTable.Entry {
    init(_ info: kinfo_proc) {
        let start = info.kp_proc.p_un.__p_starttime
        self.init(
            identity: ProcessIdentity(
                pid: info.kp_proc.p_pid,
                startTimeMicroseconds: UInt64(max(0, start.tv_sec)) * 1_000_000 + UInt64(max(0, start.tv_usec))
            ),
            parentPID: info.kp_eproc.e_ppid,
            userID: info.kp_eproc.e_ucred.cr_uid,
            command: withUnsafeBytes(of: info.kp_proc.p_comm) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
        )
    }
}
