import DarwinScopeDiagnostics
import DarwinScopeEngine
import DarwinScopeTelemetry
import Foundation

let usage = """
    usage: dscope [--interval ms] [--count n] [--top n] [--json]
           dscope --pid pid

      --interval ms  time between snapshots, 10 to 60000 (default 1000)
      --count n      snapshots to print (default: until interrupted)
      --top n        busiest processes to list (default 10)
      --json         one JSON object per snapshot
      --pid pid      list the threads of one process and exit
    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("dscope: \(message)\n\(usage)\n".utf8))
    exit(64)
}

var interval = 1000, count = Int.max, top = 10, json = false
var pid: Int32?
var arguments = CommandLine.arguments.dropFirst()
while let option = arguments.popFirst() {
    func number(_ range: ClosedRange<Int>) -> Int {
        guard let text = arguments.popFirst(), let value = Int(text), range.contains(value) else {
            fail("\(option) needs a number from \(range.lowerBound) to \(range.upperBound)")
        }
        return value
    }
    switch option {
    case "--interval": interval = number(10...60_000)
    case "--count": count = number(1...Int.max)
    case "--top": top = number(0...100_000)
    case "--json": json = true
    case "--pid": pid = Int32(number(0...Int(Int32.max)))
    case "--help", "-h":
        print(usage)
        exit(0)
    default: fail("unknown option \(option)")
    }
}

func megabytes(_ bytes: UInt64) -> String { String(format: "%.1f MB", Double(bytes) / 1_048_576) }
func percent(_ fraction: Double) -> String { String(format: "%.1f%%", fraction * 100) }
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

let source = LiveTelemetrySource()

if let pid {
    var match: ProcessIdentity?
    for await snapshot in source.snapshots(configuration: SamplingConfiguration()) {
        match = snapshot.processes.first { $0.identity.pid == pid }?.identity
        break
    }
    guard let match else {
        FileHandle.standardError.write(Data("dscope: no process \(pid)\n".utf8))
        exit(1)
    }
    do {
        let detail = try await source.inspect(match)
        print("\(detail.threads.count) threads, \(megabytes(detail.virtualBytes)) virtual")
        for thread in detail.threads {
            print("  \(String(thread.id, radix: 16))  \(thread.state)  priority \(thread.priority)  user \(milliseconds(thread.userTimeNanoseconds))  system \(milliseconds(thread.systemTimeNanoseconds))  \(thread.name ?? "")")
        }
    } catch {
        FileHandle.standardError.write(Data("dscope: cannot inspect \(pid): \(error)\n".utf8))
        exit(1)
    }
    exit(0)
}

let encoder = JSONEncoder()
encoder.dateEncodingStrategy = .iso8601
var printed = 0
var detector = BottleneckDetector()
for await snapshot in source.snapshots(configuration: SamplingConfiguration(interval: .milliseconds(interval))) {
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
