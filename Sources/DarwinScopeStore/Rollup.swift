import DarwinScopeTelemetry
import Foundation

/// Summary of a value over a period. The mean is weighted by time because sampling intervals
/// vary: a plain average would favour whichever stretch was sampled most often.
public struct Rollup: Sendable, Hashable {
    public private(set) var mean: Double
    public private(set) var minimum: Double
    public private(set) var maximum: Double
    /// Time actually observed. Less than the bucket's length when there were gaps.
    public private(set) var coveredNanoseconds: UInt64

    public init(mean: Double, minimum: Double, maximum: Double, coveredNanoseconds: UInt64) {
        self.mean = mean
        self.minimum = minimum
        self.maximum = maximum
        self.coveredNanoseconds = coveredNanoseconds
    }

    init(_ value: Double, for nanoseconds: UInt64) {
        self.init(mean: value, minimum: value, maximum: value, coveredNanoseconds: nanoseconds)
    }

    mutating func add(_ value: Double, for nanoseconds: UInt64) {
        coveredNanoseconds += nanoseconds
        mean += (value - mean) * Double(nanoseconds) / Double(coveredNanoseconds)
        minimum = min(minimum, value)
        maximum = max(maximum, value)
    }

    /// Summary of both periods together.
    public func combined(with other: Rollup) -> Rollup {
        let covered = coveredNanoseconds + other.coveredNanoseconds
        let share = covered == 0 ? 0.5 : Double(other.coveredNanoseconds) / Double(covered)
        return Rollup(
            mean: mean + (other.mean - mean) * share,
            minimum: min(minimum, other.minimum), maximum: max(maximum, other.maximum), coveredNanoseconds: covered
        )
    }
}

public enum HistoryResolution: Int, Sendable, Hashable, CaseIterable {
    case second = 1
    case tenSeconds = 10
    case minute = 60

    public var seconds: Int { rawValue }
}

public enum SystemMetric: Int, Sendable, Hashable, CaseIterable {
    /// Fraction of all cores, 0...1.
    case cpuBusy = 1
    case memoryUsedBytes = 2
    case compressorBytes = 3
    case swapUsedBytes = 4
}

public enum ProcessMetric: Int, Sendable, Hashable, CaseIterable {
    /// Cores in use; can exceed 1.
    case cpuUsage = 101
    case physicalFootprintBytes = 102
}

/// One finished stretch of time at one resolution.
struct Bucket {
    var resolution: HistoryResolution
    /// Seconds since the Unix epoch, a multiple of the resolution.
    var start: Int
    var system: [SystemMetric: Rollup] = [:]
    var processes: [ProcessIdentity: ProcessRollup] = [:]
}

struct ProcessRollup {
    var name: String
    var path: String?
    var metrics: [ProcessMetric: Rollup] = [:]
}

/// Builds the buckets of one resolution from a series of snapshots. Each resolution sees every
/// snapshot, so the coarse ones are exact and not averages of a finer selection.
struct BucketBuilder {
    let resolution: HistoryResolution
    /// How many processes to keep by CPU, and how many more by memory.
    let processLimit: Int
    private var current: Bucket?
    /// Where the previous interval ended, in nanoseconds since the Unix epoch.
    private var previousEnd: Int?

    init(resolution: HistoryResolution, processLimit: Int) {
        self.resolution = resolution
        self.processLimit = processLimit
    }

    /// Adds a snapshot and returns the buckets it completed.
    mutating func add(_ snapshot: TelemetrySnapshot) -> [Bucket] {
        // Without an interval there is no span of time for the values to describe.
        guard let interval = snapshot.intervalNanoseconds, interval > 0 else { return [] }
        let end = Int((snapshot.date.timeIntervalSince1970 * 1e9).rounded())
        var position = end - Int(interval)
        // Wall-clock time drifts against the monotonic interval, so consecutive intervals can
        // overlap slightly. Count the shared time once. If the clock was set back there is no
        // sensible overlap, and the interval is recorded where the clock says.
        if let previousEnd, previousEnd < end { position = max(position, previousEnd) }
        previousEnd = end
        let width = resolution.seconds * 1_000_000_000
        var finished: [Bucket] = []
        // An interval that crosses a boundary counts towards each bucket for its own share.
        while position < end {
            let index = Int((Double(position) / Double(width)).rounded(.down))
            let boundary = min((index + 1) * width, end)
            let start = index * resolution.seconds
            if current?.start != start {
                if let bucket = finish() { finished.append(bucket) }
                current = Bucket(resolution: resolution, start: start)
            }
            current?.add(snapshot, for: UInt64(boundary - position))
            position = boundary
        }
        return finished
    }

    /// Ends the current bucket early. A later bucket for the same period is merged when stored.
    mutating func finish() -> Bucket? {
        defer { current = nil }
        guard var bucket = current else { return nil }
        bucket.keepLargestProcesses(processLimit)
        return bucket
    }
}

extension Bucket {
    mutating func add(_ snapshot: TelemetrySnapshot, for nanoseconds: UInt64) {
        func add(_ metric: SystemMetric, _ value: Double?) {
            guard let value else { return }
            if system[metric]?.add(value, for: nanoseconds) == nil { system[metric] = Rollup(value, for: nanoseconds) }
        }
        add(.cpuBusy, snapshot.cpu?.total.busy)
        add(.memoryUsedBytes, snapshot.memory.map { Double($0.usedBytes) })
        add(.compressorBytes, snapshot.memory.map { Double($0.compressorBytes) })
        add(.swapUsedBytes, snapshot.memory.map { Double($0.swapUsedBytes) })

        for process in snapshot.processes {
            guard let metrics = process.metrics.value else { continue }
            var rollup = processes[process.identity] ?? ProcessRollup(name: process.name, path: process.executablePath)
            rollup.name = process.name
            rollup.path = process.executablePath
            func add(_ metric: ProcessMetric, _ value: Double?) {
                guard let value else { return }
                if rollup.metrics[metric]?.add(value, for: nanoseconds) == nil {
                    rollup.metrics[metric] = Rollup(value, for: nanoseconds)
                }
            }
            add(.cpuUsage, metrics.cpuUsage)
            add(.physicalFootprintBytes, Double(metrics.physicalFootprintBytes))
            processes[process.identity] = rollup
        }
    }

    mutating func keepLargestProcesses(_ limit: Int) {
        func largest(_ metric: ProcessMetric) -> Set<ProcessIdentity> {
            let ranked = processes.compactMap { identity, process in
                process.metrics[metric].map { (identity, $0.mean * Double($0.coveredNanoseconds)) }
            }
            return Set(ranked.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0))
        }
        let kept = largest(.cpuUsage).union(largest(.physicalFootprintBytes))
        processes = processes.filter { kept.contains($0.key) }
    }
}
