// Measures the cost of recording history: CPU per snapshot, bytes written, size on disk and query time.
// All data is synthetic. Run in release mode:
//   swift run -c release StoreBenchmark [seconds of history] [processes] [snapshot interval in ms] [seconds between writes]
// The defaults are 3600, 500, 1000 and the store's own. With a long interval, a month of history takes minutes:
//   swift run -c release StoreBenchmark 2592000 500 60000
import Darwin
import DarwinScopeStore
import DarwinScopeTelemetry
import Foundation

let arguments = CommandLine.arguments.dropFirst().compactMap { Int($0) }
let seconds = arguments.first ?? 3600
let processCount = arguments.dropFirst().first ?? 500
let interval = Double(arguments.dropFirst(2).first ?? 1000) / 1000

/// Bytes written to the disk for this process, and bytes it has written to files. macOS can combine
/// writes to the same place, and hours pass in seconds here, so real use may differ.
func writtenBytes() -> (disk: UInt64, files: UInt64) {
    var info = rusage_info_v6()
    _ = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0) }
    }
    return (info.ri_diskio_byteswritten, info.ri_logical_writes)
}

func cpuNanoseconds() -> UInt64 { clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) }

/// Deterministic, so that every run stores the same data.
struct Generator {
    var state: UInt64 = 1
    mutating func fraction() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(state >> 11) / Double(1 << 53)
    }
}

let start = Date(timeIntervalSince1970: 1_700_000_000)
func snapshot(_ index: Int, interval: Double, using generator: inout Generator) -> TelemetrySnapshot {
    let processes = (0..<processCount).map { number in
        // A few busy processes that change over time, and many that are nearly idle.
        let busy = (number + index / 300) % processCount < 15
        return ProcessSample(
            identity: ProcessIdentity(pid: Int32(number + 100), startTimeMicroseconds: UInt64(number)),
            parentPID: 1, userID: 501, name: "synthetic-\(number)", executablePath: "/synthetic/bin/synthetic-\(number)",
            metrics: .available(ProcessMetrics(
                cpuUsage: generator.fraction() * (busy ? 1 : 0.01), diskReadBytesPerSecond: 0,
                diskWriteBytesPerSecond: 0, powerWatts: 0, cpuTimeNanoseconds: 0,
                physicalFootprintBytes: UInt64((number * 7919) % processCount) << 20, residentBytes: 0,
                diskReadBytes: 0, diskWrittenBytes: 0, instructions: 0, cycles: 0
            ))
        )
    }
    let load = CPULoad(user: generator.fraction() / 2, system: 0.1, nice: 0, idle: 0.4)
    return TelemetrySnapshot(
        sequence: UInt64(index), date: start + Double(index) * interval,
        uptimeNanoseconds: UInt64(Double(index) * interval * 1e9), intervalNanoseconds: UInt64(interval * 1e9),
        cpu: CPUSample(total: load, cores: []),
        memory: MemorySample(
            physicalBytes: 16 << 30, freeBytes: 1 << 30, activeBytes: 0, inactiveBytes: 0, wiredBytes: 2 << 30,
            compressorBytes: 1 << 30, anonymousBytes: 5 << 30, purgeableBytes: 0, fileBackedBytes: 0,
            swapUsedBytes: 0, swapTotalBytes: 0, pressure: .normal
        ),
        processes: processes, started: [], exited: [],
        overhead: CollectionOverhead(wallNanoseconds: 0, cpuNanoseconds: 0), issues: []
    )
}

let directory = FileManager.default.temporaryDirectory.appending(path: "StoreBenchmark-\(getpid())")
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: directory) }
let file = directory.appending(path: "history.sqlite")

func bytes(_ suffix: String) -> Int {
    (try? FileManager.default.attributesOfItem(atPath: file.path + suffix)[.size] as? Int) ?? 0
}

func report(_ label: String, _ samples: [UInt64]) {
    let sorted = samples.sorted()
    let mean = Double(sorted.reduce(0, +)) / Double(sorted.count) / 1000
    print(String(format: "  %@: mean %.0f us, p99 %.0f us, max %.0f us", label, mean,
                 Double(sorted[sorted.count * 99 / 100]) / 1000, Double(sorted.last!) / 1000))
}

print("\(seconds) s of history, \(processCount) processes, one snapshot every \(interval) s")
var generator = Generator()
var configuration = StoreConfiguration()
if arguments.count > 3 { configuration.writeInterval = arguments[3] }
let store = try TelemetryStore(url: file, configuration: configuration)
let count = Int(Double(seconds) / interval)
let writtenBefore = writtenBytes()
var cpu: [UInt64] = [], wall: [UInt64] = []
for index in 1...count {
    let next = snapshot(index, interval: interval, using: &generator)
    let cpuBefore = cpuNanoseconds(), wallBefore = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    try await store.record(next)
    wall.append(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - wallBefore)
    cpu.append(cpuNanoseconds() - cpuBefore)
}
try await store.flush()
report("CPU per snapshot", cpu)
report("wall time per snapshot", wall)
print(String(format: "  share of one core: %.2f%%", Double(cpu.reduce(0, +)) / (Double(seconds) * 1e9) * 100))
let written = writtenBytes()
func perHour(_ before: UInt64, _ after: UInt64) -> UInt64 { ((after - before) * 3600 / UInt64(seconds)) >> 20 }
print("  written per hour: disk \(perHour(writtenBefore.disk, written.disk)) MiB, files \(perHour(writtenBefore.files, written.files)) MiB")
print("  database \(bytes("") / 1024) KiB, log \(bytes("-wal") / 1024) KiB")

let range = start..<(start + Double(seconds))
let process = ProcessIdentity(pid: 100, startTimeMicroseconds: 0)
for resolution in HistoryResolution.allCases {
    var samples: [[UInt64]] = [[], [], []]
    var points = 0
    for _ in 0..<20 {
        var before = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        func lap(_ index: Int) {
            let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            samples[index].append(now - before)
            before = now
        }
        points = try await store.history(of: .cpuBusy, in: range, resolution: resolution).count
        lap(0)
        _ = try await store.history(of: .cpuUsage, for: process, in: range, resolution: resolution)
        lap(1)
        _ = try await store.busiestProcesses(in: range, resolution: resolution)
        lap(2)
    }
    print("reading \(points) buckets of \(resolution.seconds) s")
    report("system series", samples[0])
    report("process series", samples[1])
    report("busiest processes", samples[2])
}
print("droppedBuckets: \(await store.droppedBuckets)")
