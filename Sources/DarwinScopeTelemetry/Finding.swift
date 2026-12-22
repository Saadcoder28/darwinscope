import Foundation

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

/// Finds bottlenecks in snapshots, which must come from the same Mac and in order. One detector can
/// go on over a pause or a change of interval.
public protocol FindingDetector: Sendable {
    /// Takes the next snapshot and returns the ongoing findings, then those that ended recently.
    mutating func add(_ snapshot: TelemetrySnapshot) -> [Finding]
}
