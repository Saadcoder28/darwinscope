import DarwinScopeTelemetry
import Foundation

// Provisional: the engine is to supply these types and the real detector. The app then keeps
// only the wording below and the sample detector.

/// One episode of something that may be slowing the Mac down.
public struct Finding: Sendable, Hashable, Codable, Identifiable {
    public enum Kind: String, Sendable, Hashable, Codable, CaseIterable {
        case cpuSaturation, runawayProcess, memoryPressure, swapGrowth, memoryGrowth, heavyDiskIO
    }

    public enum Severity: String, Sendable, Hashable, Codable, CaseIterable {
        case notice, warning, critical
    }

    /// The measurement behind a finding, with the limit it crossed.
    public struct Evidence: Sendable, Hashable, Codable {
        public enum Unit: String, Sendable, Hashable, Codable {
            /// 1 is all cores for system figures and one core for a process.
            case fraction
            case bytes, bytesPerSecond
        }

        public var observed: Double
        public var threshold: Double
        public var unit: Unit
        /// How long the limit has been exceeded.
        public var seconds: Double

        public init(observed: Double, threshold: Double, unit: Unit, seconds: Double) {
            self.observed = observed
            self.threshold = threshold
            self.unit = unit
            self.seconds = seconds
        }
    }

    /// Stays the same for as long as the episode lasts.
    public var id: String
    public var kind: Kind
    public var severity: Severity
    public var start: Date
    /// Nil while it is still going on.
    public var end: Date?
    /// Nil when it concerns the whole system.
    public var process: ProcessIdentity?
    public var evidence: [Evidence]

    public init(
        id: String, kind: Kind, severity: Severity, start: Date, end: Date? = nil,
        process: ProcessIdentity? = nil, evidence: [Evidence]
    ) {
        self.id = id
        self.kind = kind
        self.severity = severity
        self.start = start
        self.end = end
        self.process = process
        self.evidence = evidence
    }
}

public protocol FindingDetector: Sendable {
    /// Returns every current finding and those that ended recently.
    mutating func add(_ snapshot: TelemetrySnapshot) -> [Finding]
}

// MARK: Wording

extension Finding {
    public var isOngoing: Bool { end == nil }

    public var title: String {
        switch kind {
        case .cpuSaturation: "All cores are busy"
        case .runawayProcess: "A process is using a lot of CPU"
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
        case .runawayProcess:
            "This is normal while it does real work, such as a build. If you expected it to be idle, try quitting and reopening it."
        case .memoryPressure:
            "macOS is compressing or swapping memory, which slows everything down. Closing the largest apps gives memory back."
        case .swapGrowth:
            "Memory is being moved to disk, which is much slower. Look for a process whose memory keeps growing."
        case .memoryGrowth:
            "This can be a cache or a memory leak. If it never levels off, reopening the app frees the memory."
        case .heavyDiskIO:
            "Other apps that need the disk may slow down until it finishes."
        }
    }
}

extension Finding.Evidence {
    public var summary: String {
        "\(format(observed)), above the limit of \(format(threshold)) for \(Self.duration(seconds))"
    }

    private func format(_ value: Double) -> String {
        switch unit {
        case .fraction: Format.percent(value, digits: 0)
        case .bytes: Format.bytes(UInt64(min(max(value, 0), 1e18)))
        case .bytesPerSecond: Format.bytesPerSecond(value)
        }
    }

    private static func duration(_ seconds: Double) -> String {
        Duration.seconds(max(seconds, 0).rounded())
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide, maximumUnitCount: 2))
    }
}

// MARK: Sample data

/// Invented findings to go with invented telemetry. The rules are for show only.
public struct SampleFindingDetector: FindingDetector {
    private var episodes: [Finding.Kind: Finding] = [:]
    private var ended: [Finding] = []

    public init() {}

    public mutating func add(_ snapshot: TelemetrySnapshot) -> [Finding] {
        let busy = snapshot.cpu?.total.busy ?? 0
        update(.cpuSaturation, busy > 0.5, .warning, nil, busy, 0.5, .fraction, snapshot.date)
        let compiler = snapshot.processes.first { $0.name == "swift-frontend" }
        let usage = compiler?.metrics.value?.cpuUsage ?? 0
        update(.runawayProcess, usage > 1, .notice, compiler?.identity, usage, 1, .fraction, snapshot.date)
        let memory = snapshot.memory
        update(
            .memoryPressure, memory?.pressure.map { $0 != .normal } ?? false,
            memory?.pressure == .critical ? .critical : .warning, nil,
            Double(memory?.usedBytes ?? 0), Double(memory?.physicalBytes ?? 0) * 0.8, .bytes, snapshot.date
        )
        return Array(episodes.values) + ended
    }

    private mutating func update(
        _ kind: Finding.Kind, _ active: Bool, _ severity: Finding.Severity, _ process: ProcessIdentity?,
        _ observed: Double, _ threshold: Double, _ unit: Finding.Evidence.Unit, _ date: Date
    ) {
        guard active else {
            guard var finding = episodes.removeValue(forKey: kind) else { return }
            finding.end = date
            ended = Array((ended + [finding]).suffix(5))
            return
        }
        let start = episodes[kind]?.start ?? date
        episodes[kind] = Finding(
            id: "\(kind.rawValue)-\(start.timeIntervalSince1970)", kind: kind, severity: severity,
            start: start, process: process,
            evidence: [.init(
                observed: observed, threshold: threshold, unit: unit, seconds: date.timeIntervalSince(start)
            )]
        )
    }
}
