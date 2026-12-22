import DarwinScopeTelemetry
import Foundation

// The engine decides what is a finding. How it is explained is decided here.

extension Finding {
    public var isOngoing: Bool { end == nil }

    public var title: String {
        switch kind {
        case .cpuSaturation: "All cores are busy"
        case .highProcessCPU: "A process is using a lot of CPU"
        case .memoryPressure: "Memory is running short"
        case .swapGrowth: "Swap use is growing"
        case .memoryGrowth: "A process keeps using more memory"
        case .heavyDiskIO: "A process is using the disk heavily"
        }
    }

    /// Says what may help, not what is wrong: a measurement cannot tell a fault from real work.
    public var advice: String {
        switch kind {
        case .cpuSaturation:
            "Work is probably waiting for a free core. Look at the busiest processes to see whether they are doing something you asked for."
        case .highProcessCPU:
            "This is normal while it does real work, such as a build. If you expected it to be idle, try quitting and reopening it."
        case .memoryPressure:
            "macOS is short of free memory, which can slow everything down. Closing the largest apps gives memory back."
        case .swapGrowth:
            "Memory is being moved to disk, which is much slower. Look for a process whose memory keeps growing."
        case .memoryGrowth:
            "This can be a cache or a memory leak. If it never levels off, reopening the app frees the memory."
        case .heavyDiskIO:
            "Other apps that need the disk may slow down until it finishes."
        }
    }

    /// One line for each measurement. The latest value can be under the limit, because an episode
    /// ends only once the value has stayed clearly lower for a while.
    public var evidenceLines: [String] {
        evidence.map { evidence in
            let time = Self.duration(evidence.seconds)
            guard evidence.unit != .level else {
                return "\(evidence.name): \(evidence.format(evidence.observed)), highest \(evidence.format(evidence.peak)), for \(time)"
            }
            return "\(evidence.name): \(isOngoing ? "now" : "last") \(evidence.format(evidence.observed)), highest \(evidence.format(evidence.peak)), limit \(evidence.format(evidence.threshold)), for \(time)"
        }
    }

    private static func duration(_ seconds: Double) -> String {
        Duration.seconds(max(seconds, 0).rounded())
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide, maximumUnitCount: 2))
    }
}

private extension Finding.Evidence {
    var name: String {
        switch metric {
        case .systemCPU: "Share of all cores"
        case .processCPU: "CPU, where 100% is one core"
        case .memoryPressureLevel: "Memory pressure"
        case .swapGrowth: "Swap growth over 10 minutes"
        case .footprintGrowth: "Memory growth over 10 minutes"
        case .diskThroughput: "Reading and writing"
        }
    }

    func format(_ value: Double) -> String {
        switch unit {
        case .fraction, .cores: Format.percent(value, digits: 0)
        case .level: value >= 2 ? "critical" : value >= 1 ? "warning" : "normal"
        case .bytes: Format.bytes(UInt64(min(max(value, 0), 1e18)))
        case .bytesPerSecond: Format.bytesPerSecond(value)
        }
    }
}

// MARK: Sample data

/// Invented findings to go with invented telemetry. The rules are for show only: they react at
/// once, where real ones wait to be sure.
public struct SampleFindingDetector: FindingDetector {
    private var episodes: [Finding.Kind: Finding] = [:]
    private var ended: [Finding] = []

    public init() {}

    public mutating func add(_ snapshot: TelemetrySnapshot) -> [Finding] {
        let date = snapshot.date
        update(.cpuSaturation, .systemCPU, snapshot.cpu?.total.busy ?? 0, limit: 0.5, .warning, nil, date)
        let compiler = snapshot.processes.first { $0.name == "swift-frontend" }
        update(.highProcessCPU, .processCPU, compiler?.metrics.value?.cpuUsage ?? 0, limit: 1, .notice, compiler, date)
        let level: Double = switch snapshot.memory?.pressure {
        case .critical: 2
        case .warning: 1
        default: 0
        }
        update(.memoryPressure, .memoryPressureLevel, level, limit: 1, level > 1 ? .critical : .warning, nil, date)
        return episodes.values.sorted { $0.start > $1.start } + ended
    }

    private mutating func update(
        _ kind: Finding.Kind, _ metric: Finding.Evidence.Metric, _ value: Double, limit: Double,
        _ severity: Finding.Severity, _ process: ProcessSample?, _ date: Date
    ) {
        let current = episodes[kind]
        guard value >= limit else {
            guard var finding = current else { return }
            finding.end = date
            episodes[kind] = nil
            ended = Array(([finding] + ended).prefix(5))
            return
        }
        let start = current?.start ?? date
        episodes[kind] = Finding(
            id: "\(kind.rawValue)-\(start.timeIntervalSince1970)", kind: kind,
            severity: max(severity, current?.severity ?? severity),
            start: start, process: process?.identity, processName: process?.name,
            evidence: [.init(
                metric: metric, observed: value, peak: max(value, current?.evidence.first?.peak ?? value),
                threshold: limit, seconds: date.timeIntervalSince(start)
            )]
        )
    }
}
