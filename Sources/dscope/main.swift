import DarwinScopeDiagnostics
import DarwinScopeEngine
import DarwinScopeStore
import DarwinScopeTelemetry
import Foundation

let usage = """
    usage: dscope [--interval ms] [--count n] [--top n] [--json] [--save file]
           dscope --history file [--last minutes] [--top n]
           dscope --pid pid
           dscope profile [--rate n] [--seconds n] [--top n] [--json] program [arguments]

      --interval ms  time between snapshots, 10 to 60000 (default 1000)
      --count n      snapshots to print (default: until interrupted)
      --top n        busiest processes to list (default 10)
      --json         one JSON object per snapshot
      --save file    also record history in this file, including the names and paths of
                     the 10 largest processes by CPU and the 10 largest by memory
      --history file show recorded history and exit; while it is being recorded, the last
                     minute can be missing
      --last minutes how far back to show (default 60)
      --pid pid      list the threads of one process and exit

    profile starts a program, samples its call stacks and shows where its time went. It works with
    this package's test programs, by name (SyntheticWorkload, PhaseWorkload, AlgorithmWorkload),
    and with programs built to hand over access to themselves, by path. Any other program is
    ended after 5 seconds. The program's own output goes to standard error.

      --rate n       samples per second, 10 to 1000 (default: adaptive)
      --seconds n    how long to profile, 1 to 3600 (default 10)
    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("dscope: \(message)\n\(usage)\n".utf8))
    exit(64)
}

func warn(_ message: String) { FileHandle.standardError.write(Data("dscope: \(message)\n".utf8)) }
func stop(_ message: String) -> Never {
    warn(message)
    exit(1)
}

func percent(_ fraction: Double) -> String { String(format: "%.1f%%", fraction * 100) }

if CommandLine.arguments.dropFirst().first == "profile" {
    await printProfile(CommandLine.arguments.dropFirst(2))
    exit(0)
}

var interval = 1000, count = Int.max, top = 10, json = false
var pid: Int32?
var savePath: String?, historyPath: String?, minutes = 60
var arguments = CommandLine.arguments.dropFirst()
while let option = arguments.popFirst() {
    func number(_ range: ClosedRange<Int>) -> Int {
        guard let text = arguments.popFirst(), let value = Int(text), range.contains(value) else {
            fail("\(option) needs a number from \(range.lowerBound) to \(range.upperBound)")
        }
        return value
    }
    func path() -> String {
        guard let text = arguments.popFirst(), !text.isEmpty, !text.hasPrefix("--") else { fail("\(option) needs a file") }
        return text
    }
    switch option {
    case "--interval": interval = number(10...60_000)
    case "--count": count = number(1...Int.max)
    case "--top": top = number(0...100_000)
    case "--json": json = true
    case "--save": savePath = path()
    case "--history": historyPath = path()
    case "--last": minutes = number(1...43_200)
    case "--pid": pid = Int32(number(0...Int(Int32.max)))
    case "--help", "-h":
        print(usage)
        exit(0)
    default: fail("unknown option \(option)")
    }
}

func megabytes(_ bytes: UInt64) -> String { String(format: "%.1f MB", Double(bytes) / 1_048_576) }
func milliseconds(_ nanoseconds: UInt64) -> String { String(format: "%.2f ms", Double(nanoseconds) / 1e6) }

func describe(_ finding: Finding) -> String {
    func value(_ value: Double, _ unit: Finding.Evidence.Unit) -> String {
        switch unit {
        case .fraction: percent(value)
        case .cores: String(format: "%.1f cores", value)
        case .level: value >= 2 ? "critical" : "warning"
        case .bytes: megabytes(UInt64(max(value, 0)))
        case .bytesPerSecond: megabytes(UInt64(max(value, 0))) + "/s"
        }
    }
    let process = finding.process.map { ", \($0.pid) \(finding.processName ?? "")" } ?? ""
    let evidence = finding.evidence.map {
        "\($0.metric.rawValue) \(value($0.observed, $0.unit)), limit \(value($0.threshold, $0.unit)), for \(Int($0.seconds)) s"
    }
    return "\(finding.severity.rawValue) \(finding.kind.rawValue)\(process): \(evidence.joined(separator: "; "))"
}

// Output to a file or pipe is block-buffered by default, which would delay live snapshots and
// lose the last ones when the tool is interrupted.
setlinebuf(stdout)

if let historyPath {
    do {
        try await printHistory(path: historyPath, minutes: minutes, top: top)
        exit(0)
    } catch {
        stop("cannot read \(historyPath): \(error)")
    }
}

let source = LiveTelemetrySource()

if let pid {
    var match: ProcessIdentity?
    for await snapshot in source.snapshots(configuration: SamplingConfiguration()) {
        match = snapshot.processes.first { $0.identity.pid == pid }?.identity
        break
    }
    guard let match else {
        stop("no process \(pid)")
    }
    do {
        let detail = try await source.inspect(match)
        print("\(detail.threads.count) threads, \(megabytes(detail.virtualBytes)) virtual")
        for thread in detail.threads {
            print("  \(String(thread.id, radix: 16))  \(thread.state)  priority \(thread.priority)  user \(milliseconds(thread.userTimeNanoseconds))  system \(milliseconds(thread.systemTimeNanoseconds))  \(thread.name ?? "")")
        }
    } catch {
        stop("cannot inspect \(pid): \(error)")
    }
    exit(0)
}

let store: TelemetryStore?
do {
    store = try savePath.map { try TelemetryStore(url: URL(filePath: $0)) }
} catch {
    stop("cannot save to \(savePath ?? ""): \(error)")
}

let encoder = JSONEncoder()
encoder.dateEncodingStrategy = .iso8601
var printed = 0
var detector = BottleneckDetector()
var saveProblem: String?
let (snapshots, stopper) = interruptible(source.snapshots(configuration: SamplingConfiguration(interval: .milliseconds(interval))))
for await snapshot in snapshots {
    if let store {
        var problem: String?
        do { try await store.record(snapshot) } catch { problem = String(describing: error) }
        if let problem, problem != saveProblem { warn("cannot save, will try again: \(problem)") }
        saveProblem = problem
    }
    if json {
        print(String(decoding: try encoder.encode(snapshot), as: UTF8.self))
    } else {
        let restricted = snapshot.processes.count { $0.metrics == .restricted }
        print("#\(snapshot.sequence)  \(snapshot.processes.count) processes (\(restricted) restricted), +\(snapshot.started.count) -\(snapshot.exited.count), collected in \(milliseconds(snapshot.overhead.wallNanoseconds)) (\(milliseconds(snapshot.overhead.cpuNanoseconds)) CPU)")
        if let cpu = snapshot.cpu {
            print("  CPU \(percent(cpu.total.busy)) busy  user \(percent(cpu.total.user))  system \(percent(cpu.total.system))")
            for cluster in source.host.clusters {
                let cores = cpu.cores.filter { $0.clusterLevel == cluster.level }
                print("    \(cluster.name): \(cores.map { "\($0.index)=\(percent($0.load.busy))" }.joined(separator: " "))")
            }
        }
        if let memory = snapshot.memory {
            print("  Memory \(megabytes(memory.usedBytes)) used of \(megabytes(memory.physicalBytes)), compressor \(megabytes(memory.compressorBytes)), swap \(megabytes(memory.swapUsedBytes)), pressure \(memory.pressure?.rawValue ?? "unknown")")
        }
        if let network = snapshot.network, let received = network.receivedBytesPerSecond, let sent = network.sentBytesPerSecond {
            func rates(_ received: Double?, _ sent: Double?) -> String {
                String(format: "in %.1f KB/s out %.1f KB/s", (received ?? 0) / 1024, (sent ?? 0) / 1024)
            }
            print("  Network \(rates(received, sent))")
            for interface in network.interfaces where (interface.received.bytesPerSecond ?? 0) + (interface.sent.bytesPerSecond ?? 0) > 0 {
                print("    \(interface.name): \(rates(interface.received.bytesPerSecond, interface.sent.bytesPerSecond))\(interface.kind == .adapter ? "" : " (\(interface.kind.rawValue), not in the total)")")
            }
        }
        let busiest = snapshot.processes
            .compactMap { process in process.metrics.value.map { (process, $0) } }
            .sorted { ($0.1.cpuUsage ?? 0) > ($1.1.cpuUsage ?? 0) }
            .prefix(top)
        for (process, metrics) in busiest {
            let cpu = metrics.cpuUsage.map(percent) ?? "-"
            print("  \(process.identity.pid)\t\(cpu)\t\(megabytes(metrics.physicalFootprintBytes))\t\(process.name)")
        }
        for finding in detector.add(snapshot) where finding.end == nil { print("  * \(describe(finding))") }
        for issue in snapshot.issues { print("  ! \(issue.subsystem.rawValue): \(issue.message)") }
    }
    printed += 1
    if printed >= count { break }
}
stopper.cancel()
do { try await store?.flush() } catch { stop("the last history could not be saved: \(error)") }
