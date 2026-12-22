import DarwinScopeTelemetry
import Foundation

// Provisional copy of the engine's types from branch engine/diagnostics, up to "Wording".
// Delete it once they are in DarwinScopeTelemetry.

/// One episode of something that may be slowing the Mac down.
public struct Finding: Sendable, Hashable, Codable, Identifiable {
    public enum Kind: String, Sendable, Hashable, Codable, CaseIterable {
        /// About the whole system.
        case cpuSaturation, memoryPressure, swapGrowth
        /// About one process. High use can be real work: a measurement cannot tell it from a fault.
        case highProcessCPU, memoryGrowth, heavyDiskIO
    }

    public enum Severity: String, Sendable, Hashable, Codable, CaseIterable, Comparable {
        case notice, warning, critical

        public static func < (a: Severity, b: Severity) -> Bool {
            allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
        }
    }

    /// The measurement behind a finding, with the limit it crossed.
    public struct Evidence: Sendable, Hashable, Codable {
        public enum Metric: String, Sendable, Hashable, Codable, CaseIterable {
            case systemCPU, processCPU, memoryPressureLevel, swapGrowth, footprintGrowth, diskThroughput

            public var unit: Unit {
                switch self {
                case .systemCPU: .fraction
                case .processCPU: .cores
                case .memoryPressureLevel: .level
                case .swapGrowth, .footprintGrowth: .bytes
                case .diskThroughput: .bytesPerSecond
                }
            }
        }

        public enum Unit: String, Sendable, Hashable, Codable, CaseIterable {
            /// Share of all cores: 1 means every core is busy.
            case fraction
            /// 1 is one core fully busy, and a process can use more.
            case cores
            /// The kernel's memory pressure: 1 is warning and 2 is critical.
            case level
            case bytes, bytesPerSecond
        }

        public var metric: Metric
        /// Latest value, or the last one if the episode has ended.
        public var observed: Double
        /// Highest value of the episode.
        public var peak: Double
        /// The limit that applied to `observed`.
        public var threshold: Double
        /// How long the condition has held, without time asleep.
        public var seconds: Double

        public var unit: Unit { metric.unit }

        public init(metric: Metric, observed: Double, peak: Double, threshold: Double, seconds: Double) {
            self.metric = metric
            self.observed = observed
            self.peak = peak
            self.threshold = threshold
            self.seconds = seconds
        }
    }

    /// Stays the same for the whole episode, and is unique among the findings of one detector.
    public var id: String
    public var kind: Kind
    /// Highest severity the episode has reached.
    public var severity: Severity
    /// When the condition began, which is before it had lasted long enough to be reported.
    public var start: Date
    /// Nil while it is still going on.
    public var end: Date?
    /// Nil when it concerns the whole system.
    public var process: ProcessIdentity?
    /// Kept here because the process may be gone from later snapshots.
    public var processName: String?
    public var evidence: [Evidence]

    public init(
        id: String, kind: Kind, severity: Severity, start: Date, end: Date? = nil,
        process: ProcessIdentity? = nil, processName: String? = nil, evidence: [Evidence]
    ) {
        self.id = id
        self.kind = kind
        self.severity = severity
        self.start = start
        self.end = end
        self.process = process
        self.processName = processName
        self.evidence = evidence
    }
}

/// Finds bottlenecks in the snapshots of one sampling session.
public protocol FindingDetector: Sendable {
    /// Takes the next snapshot and returns the ongoing findings, then those that ended recently.
    mutating func add(_ snapshot: TelemetrySnapshot) -> [Finding]
}

// MARK: Wording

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
