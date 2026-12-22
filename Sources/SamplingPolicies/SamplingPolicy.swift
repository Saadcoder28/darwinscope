/// The sampling policies compared in docs/research/experiment-methodology.md, section 4.
///
/// Everything here is pure: time, counters and samples come in as arguments, so the same code
/// runs live, in tests and in offline replay.
public enum PolicyKind: String, Sendable, CaseIterable, Codable {
    /// Fixed rate, profile of the last second. Common practice.
    case fixedWindow = "fixed-window"
    /// Fixed rate, profile since the last detected change. The main baseline.
    case fixedSegments = "fixed-segments"
    /// Confidence target, with changes detected from the stacks only.
    case targetStacks = "target-stacks"
    /// Confidence target, with process counters as an extra trigger. The method under study.
    case targetCounters = "target-counters"

    var usesCounters: Bool { self == .fixedSegments || self == .targetCounters }
}

public struct PolicyConfiguration: Sendable, Hashable, Codable {
    public var kind: PolicyKind
    /// Samples per second for the fixed policies. Ignored by the others.
    public var fixedRate: Double
    /// Samples after which a profile is precise enough. Ignored by the fixed policies. A function
    /// with true share p then has a standard error of sqrt(p * (1 - p) / n).
    public var targetSamples: Int
    public var minimumRate = 10.0
    public var maximumRate = 1000.0
    /// Relative change in instructions per cycle that counts as a change of behaviour.
    public var counterThreshold = 0.2

    public init(kind: PolicyKind, fixedRate: Double = 100, targetSamples: Int = 200) {
        self.kind = kind
        self.fixedRate = fixedRate
        self.targetSamples = targetSamples
    }
}

/// What happened in one control window.
public struct PolicyWindow: Sendable, Hashable {
    /// The function seen in each sample, as a number chosen by the caller.
    public var functions: [Int]
    /// Nil when the target ran too little to tell.
    public var instructionsPerCycle: Double?

    public init(functions: [Int], instructionsPerCycle: Double?) {
        self.functions = functions
        self.instructionsPerCycle = instructionsPerCycle
    }
}

public enum DetectedChange: String, Sendable, Hashable, Codable {
    case counters, stacks
}

public struct SamplingPolicy: Sendable {
    /// Length of a control window. Counters lag by up to about 11 ms, so much shorter windows
    /// would mostly see their granularity.
    public static let windowNanoseconds: UInt64 = 50_000_000
    /// Windows in the last second.
    private static let recentWindows = 20
    /// The stack test runs on every fourth window, 5 times a second.
    private static let testInterval = 4

    public let configuration: PolicyConfiguration
    /// Samples since the last change, including the recent ones.
    private var segment: [Int: Int] = [:]
    private var segmentCount = 0
    /// The functions sampled in each recent window, oldest first.
    private var recent: [[Int]] = []
    private var reference: Double?
    private var windows = 0

    public init(_ configuration: PolicyConfiguration) { self.configuration = configuration }

    /// Samples per second to aim for in the next window.
    public var rate: Double {
        switch configuration.kind {
        case .fixedWindow, .fixedSegments:
            min(max(configuration.fixedRate, configuration.minimumRate), configuration.maximumRate)
        case .targetStacks, .targetCounters:
            segmentCount < configuration.targetSamples ? configuration.maximumRate : configuration.minimumRate
        }
    }

    /// Current estimate of each function's share of time. Empty before the first sample.
    public var profile: [Int: Double] {
        let counts = configuration.kind == .fixedWindow ? Self.count(recent) : segment
        let total = counts.values.reduce(0, +)
        return counts.mapValues { Double($0) / Double(total) }
    }

    /// Takes in one finished window. Returns how a change was detected, if it was.
    public mutating func observe(_ window: PolicyWindow) -> DetectedChange? {
        defer { windows += 1 }
        var change: DetectedChange?
        if configuration.kind.usesCounters, let ipc = window.instructionsPerCycle, ipc > 0 {
            if let reference, abs(ipc / reference - 1) <= configuration.counterThreshold {
                self.reference = 0.9 * reference + 0.1 * ipc
            } else {
                if reference != nil { change = .counters }
                reference = ipc
            }
        }
        if change != nil {
            // The samples of this window stay: the change may have come at its start.
            recent = []
            segment = [:]
            segmentCount = 0
        }
        recent.append(window.functions)
        if recent.count > Self.recentWindows { recent.removeFirst() }
        for function in window.functions { segment[function, default: 0] += 1 }
        segmentCount += window.functions.count

        if configuration.kind != .fixedWindow, windows % Self.testInterval == 0 {
            let new = Self.count(recent)
            let old = segment.merging(new) { $0 - $1 }
            if ChangeTest.differs(old, new) {
                segment = new
                segmentCount = new.values.reduce(0, +)
                change = change ?? .stacks
            }
        }
        return change
    }

    private static func count(_ windows: [[Int]]) -> [Int: Int] {
        windows.joined().reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }
}

/// Two-sample chi-square test for whether two sets of samples come from different profiles.
enum ChangeTest {
    static let minimumOld = 20
    static let minimumNew = 8

    /// The bar is six standard deviations above the expected value, to limit false alarms.
    static func differs(_ old: [Int: Int], _ new: [Int: Int]) -> Bool {
        let oldCount = Double(old.values.reduce(0, +)), newCount = Double(new.values.reduce(0, +))
        guard oldCount >= Double(minimumOld), newCount >= Double(minimumNew) else { return false }
        let oldWeight = (newCount / oldCount).squareRoot(), newWeight = (oldCount / newCount).squareRoot()
        var statistic = 0.0, functions = 0.0
        for function in Set(old.keys).union(new.keys) {
            let a = Double(old[function] ?? 0), b = Double(new[function] ?? 0)
            guard a + b > 0 else { continue }
            let difference = oldWeight * a - newWeight * b
            statistic += difference * difference / (a + b)
            functions += 1
        }
        let degrees = max(functions - 1, 1)
        return statistic > degrees + 6 * (2 * degrees).squareRoot()
    }
}
