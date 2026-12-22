import DarwinScopeTelemetry
import Foundation

func identity(_ pid: Int32) -> ProcessIdentity { ProcessIdentity(pid: pid, startTimeMicroseconds: 7) }

func process(
    _ pid: Int32, cpu: Double? = 0, memory: UInt64 = 0, name: String? = nil, metrics: ProcessMetricsResult? = nil
) -> ProcessSample {
    ProcessSample(
        identity: identity(pid), parentPID: 1, userID: 501, name: name ?? "test-\(pid)", executablePath: nil,
        metrics: metrics ?? .available(ProcessMetrics(
            cpuUsage: cpu, diskReadBytesPerSecond: nil, diskWriteBytesPerSecond: nil, powerWatts: nil,
            cpuTimeNanoseconds: 0, physicalFootprintBytes: memory, residentBytes: 0, diskReadBytes: 0,
            diskWrittenBytes: 0, instructions: 0, cycles: 0
        ))
    )
}

/// `seconds` is the wall-clock time since the Unix epoch.
func snapshot(
    at seconds: Double, interval: Double?, cpu: Double? = nil, processes: [ProcessSample] = []
) -> TelemetrySnapshot {
    TelemetrySnapshot(
        sequence: 0, date: Date(timeIntervalSince1970: seconds), uptimeNanoseconds: 0,
        intervalNanoseconds: interval.map { UInt64($0 * 1e9) },
        cpu: cpu.map { CPUSample(total: CPULoad(user: $0, system: 0, nice: 0, idle: 1 - $0), cores: []) },
        memory: nil, processes: processes, started: [], exited: [],
        overhead: CollectionOverhead(wallNanoseconds: 0, cpuNanoseconds: 0), issues: []
    )
}

func date(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

/// A directory of its own for each test, removed afterwards.
final class TemporaryDirectory {
    let url = FileManager.default.temporaryDirectory.appending(path: "DarwinScopeStoreTests-\(UUID().uuidString)")
    var database: URL { url.appending(path: "history.sqlite") }

    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }
}
