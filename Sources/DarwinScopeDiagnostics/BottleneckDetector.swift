import DarwinScopeTelemetry
import Foundation

/// Finds bottlenecks with fixed rules. It only looks at snapshots, so it reads nothing from the
/// system and works the same on recorded or invented ones.
public struct BottleneckDetector: FindingDetector {
    private struct Key: Hashable {
        var kind: Finding.Kind
        var process: ProcessIdentity?
    }

    private struct Episode {
        var finding: Finding
        /// Seconds the condition has held.
        var held: Double
        /// Set while the value is low enough to end the episode.
        var low: (since: Date, seconds: Double)?
        var isReported = false
    }

    private struct ProcessState {
        var cpu: Double?
        var disk: Double?
        var footprint: Growth
    }

    private let rules: DetectionRules
    private var episodes: [Key: Episode] = [:]
    private var ended: [Finding] = []
    private var processes: [ProcessIdentity: ProcessState] = [:]
    private var systemCPU: Double?
    private var swap: Growth
    private var count = 0
    private var last: (uptime: Double, date: Date)?

    public init(rules: DetectionRules = DetectionRules()) {
        self.rules = rules
        swap = Growth(steps: rules.growthSteps, of: rules.growthStep)
    }

    public mutating func add(_ snapshot: TelemetrySnapshot) -> [Finding] {
        // Only the time this snapshot covers. After dropped snapshots, nothing is known about the rest.
        let elapsed = Double(snapshot.intervalNanoseconds ?? 0) / 1e9
        let uptime = Double(snapshot.uptimeNanoseconds) / 1e9
        if let last, !(0...rules.longestGap).contains(uptime - elapsed - last.uptime + 0.001) {
            for key in Array(episodes.keys) { end(key, at: last.date) }
            systemCPU = nil
            processes = [:]
            swap = Growth(steps: rules.growthSteps, of: rules.growthStep)
        }
        last = (uptime, snapshot.date)

        // A missing value neither prolongs nor ends an episode.
        if let busy = snapshot.cpu?.total.busy {
            let value = smooth(systemCPU, busy, elapsed)
            systemCPU = value
            follow(.cpuSaturation, .systemCPU, value, rules.systemCPU, elapsed, snapshot.date)
        }
        if let memory = snapshot.memory { check(memory, elapsed, uptime, snapshot.date) }
        // Without a process list, no process is known to have ended.
        if !snapshot.issues.contains(where: { $0.subsystem == .processes }) {
            check(snapshot.processes, elapsed, uptime, snapshot.date)
        }
        return episodes.values.filter(\.isReported).map(\.finding).sorted { $0.start > $1.start } + ended.reversed()
    }

    private mutating func check(_ memory: MemorySample, _ elapsed: Double, _ uptime: Double, _ date: Date) {
        let rules = rules
        if let pressure = memory.pressure {
            let level: Double = switch pressure { case .normal: 0; case .warning: 1; case .critical: 2 }
            follow(
                .memoryPressure, .memoryPressureLevel, level, threshold: 1, isHigh: level >= 1,
                severity: { $0 < rules.memoryPressureAfter ? nil : pressure == .critical ? .critical : .warning },
                elapsed, date
            )
        }
        swap.add(Double(memory.swapUsedBytes), at: uptime)
        if let (_, growth, _) = swap.result {
            follow(
                .swapGrowth, .swapGrowth, growth, threshold: rules.swapGrowth, isHigh: growth >= rules.swapGrowth,
                severity: { _ in .warning }, elapsed, date
            )
        }
    }

    private mutating func check(_ samples: [ProcessSample], _ elapsed: Double, _ uptime: Double, _ date: Date) {
        // `exited` would miss processes whose exit was in a dropped snapshot.
        let present = Set(samples.filter { $0.metrics != .exited }.map(\.identity))
        processes = processes.filter { present.contains($0.key) }
        for key in episodes.keys where key.process.map({ !present.contains($0) }) ?? false {
            end(key, at: date)
        }

        for sample in samples {
            guard let metrics = sample.metrics.value else { continue }
            var state = processes[sample.identity]
                ?? ProcessState(footprint: Growth(steps: rules.growthSteps, of: rules.growthStep))
            if let usage = metrics.cpuUsage {
                let value = smooth(state.cpu, usage, elapsed)
                state.cpu = value
                follow(.highProcessCPU, .processCPU, value, rules.processCPU, elapsed, date, sample)
            }
            if let read = metrics.diskReadBytesPerSecond, let write = metrics.diskWriteBytesPerSecond {
                let value = smooth(state.disk, read + write, elapsed)
                state.disk = value
                follow(.heavyDiskIO, .diskThroughput, value, rules.diskThroughput, elapsed, date, sample)
            }
            state.footprint.add(Double(metrics.physicalFootprintBytes), at: uptime)
            if let (before, growth, growingSteps) = state.footprint.result {
                let threshold = max(rules.footprintGrowth, before * rules.footprintGrowthShare)
                follow(
                    .memoryGrowth, .footprintGrowth, growth, threshold: threshold,
                    isHigh: growth >= threshold && growingSteps >= rules.growingSteps,
                    severity: { _ in .notice }, elapsed, date, sample
                )
            }
            processes[sample.identity] = state
        }
    }

    /// Moving average that does not depend on how often snapshots are taken.
    private func smooth(_ previous: Double?, _ value: Double, _ elapsed: Double) -> Double {
        guard let previous else { return value }
        return previous + (value - previous) * (1 - exp(-elapsed / rules.smoothing))
    }

    private mutating func follow(
        _ kind: Finding.Kind, _ metric: Finding.Evidence.Metric, _ value: Double, _ rule: DetectionRules.Level,
        _ elapsed: Double, _ date: Date, _ process: ProcessSample? = nil
    ) {
        follow(
            kind, metric, value, threshold: rule.threshold, isHigh: value >= rule.threshold,
            severity: { held in
                if let warning = rule.warningAfter, held >= warning { return .warning }
                return held >= rule.noticeAfter ? .notice : nil
            }, elapsed, date, process
        )
    }

    /// - Parameter severity: For a condition that has held this many seconds; nil: do not report it yet.
    private mutating func follow(
        _ kind: Finding.Kind, _ metric: Finding.Evidence.Metric, _ value: Double, threshold: Double, isHigh: Bool,
        severity: (Double) -> Finding.Severity?, _ elapsed: Double, _ date: Date, _ process: ProcessSample? = nil
    ) {
        let key = Key(kind: kind, process: process?.identity)
        var episode: Episode
        if let ongoing = episodes[key] {
            episode = ongoing
        } else {
            guard isHigh else { return }
            count += 1
            episode = Episode(
                finding: Finding(
                    id: "\(kind.rawValue)-\(count)", kind: kind, severity: .notice,
                    // The value describes the time since the previous snapshot.
                    start: date.addingTimeInterval(-elapsed),
                    process: process?.identity, processName: process?.name, evidence: []
                ),
                held: 0
            )
        }

        if value < threshold * rules.endShare {
            // What was never reported needs no end.
            guard episode.isReported else { return episodes[key] = nil }
            let low = (
                since: episode.low?.since ?? date.addingTimeInterval(-elapsed),
                seconds: (episode.low?.seconds ?? 0) + elapsed
            )
            episode.low = low
            episodes[key] = episode
            if low.seconds >= rules.endsAfter { end(key, at: low.since) }
            return
        }
        episode.low = nil
        episode.held += elapsed
        let peak = max(value, episode.finding.evidence.first?.peak ?? value)
        episode.finding.evidence = [
            .init(metric: metric, observed: value, peak: peak, threshold: threshold, seconds: episode.held)
        ]
        if let severity = severity(episode.held) {
            episode.finding.severity = max(severity, episode.finding.severity)
            episode.isReported = true
        }
        episodes[key] = episode
    }

    private mutating func end(_ key: Key, at date: Date) {
        guard var episode = episodes.removeValue(forKey: key), episode.isReported else { return }
        // The wall clock can be set back.
        episode.finding.end = max(date, episode.finding.start)
        ended.append(episode.finding)
        if ended.count > rules.endedLimit { ended.removeFirst() }
    }
}
