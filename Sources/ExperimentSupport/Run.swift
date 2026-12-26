import Darwin
import DarwinScopeEngine
import Foundation
import SamplingPolicies

/// Everything about one run except its windows. Saved as <id>.json, see Experiments/README.md.
public struct RunRecord: Sendable, Codable {
    public var run: PlannedRun
    /// Nil for a run without sampling.
    public var configuration: PolicyConfiguration?
    public var startedAt: Date
    /// System load in the 5 s stretches before the run. Empty if the check was skipped.
    public var quietReadings: [Double] = []
    /// The measured part, after the warm-up. Uptime, like every time in the windows and the log.
    public var measuredFrom: UInt64
    public var measuredSeconds: Int
    /// Profiler CPU over the whole run, warm-up included. Nil without sampling.
    public var profilerShare: Double?
    /// Names for the function numbers in the samples and estimates. The first is for samples in none
    /// of the timed functions.
    public var functions: [String]
    var readings: [Monitor.Reading]
    /// The target's share of one core in each measured second.
    public var targetShares: [Double]
    public var isDisturbed: Bool
    /// Whether replaying the windows detected the same changes. Nil without sampling.
    public var replayMatches: Bool?
    /// Only for a run with one of Apple's profilers.
    public var tool: ToolRecord?

    /// Whether the run has to be repeated.
    public var isUnusable: Bool { isDisturbed || tool?.isComplete == false }

    /// Profiler CPU over wall time, one core being 1. Includes the warm-up, because its samples
    /// still improve the estimate afterwards.
    public static func profilerShare(_ windows: [ProfileWindow]) -> Double {
        let wall = windows.reduce(0) { $0 + $1.durationNanoseconds }
        return wall == 0 ? 0 : Double(windows.reduce(0) { $0 + $1.profilerNanoseconds }) / Double(wall)
    }
}

/// Where the files of one run are.
public struct RunFiles: Sendable {
    let directory: URL
    let id: String

    public init(_ directory: URL, _ id: String) {
        self.directory = directory
        self.id = id
    }

    var record: URL { directory.appending(path: "\(id).json") }
    var windows: URL { directory.appending(path: "\(id).windows.jsonl") }
    var estimates: URL { directory.appending(path: "\(id).estimates.jsonl") }
    /// Only there during a run. Its contents end up in the record.
    var readings: URL { directory.appending(path: "\(id).readings.jsonl") }
    var log: URL { directory.appending(path: "\(id).log") }
    /// What xctrace records. It can name other processes, so it is not for publishing.
    var trace: URL { directory.appending(path: "\(id).trace") }
    /// The samples in the trace.
    var export: URL { directory.appending(path: "\(id).time-profile.xml") }

    public func readRecord() throws -> RunRecord {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(RunRecord.self, from: Data(contentsOf: record))
    }

    public func readWindows() throws -> [ProfileWindow] {
        try Self.readLines(windows)
    }

    static func readLines<Value: Decodable>(_ url: URL) throws -> [Value] {
        try Data(contentsOf: url).split(separator: UInt8(ascii: "\n")).map { try JSONDecoder().decode(Value.self, from: $0) }
    }

    func write(_ value: RunRecord) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        // Written last and in one step, so a run with a record is a complete one.
        try encoder.encode(value).write(to: record, options: .atomic)
    }

    func write(_ shares: [[Double]]) throws {
        let encoder = JSONEncoder()
        var data = Data()
        for line in shares { data += try encoder.encode(line) + [UInt8(ascii: "\n")] }
        try data.write(to: estimates)
    }
}

/// Saves values as they come, one JSON object per line, so that memory use stays level and a crash
/// loses little.
final class LineWriter<Value: Encodable & Sendable>: @unchecked Sendable {
    // The queue protects both.
    private let handle: FileHandle
    private var failure: (any Error)?
    private let queue = DispatchQueue(label: "lines", qos: .utility, autoreleaseFrequency: .workItem)

    init(_ url: URL) throws {
        try Data().write(to: url)
        handle = try FileHandle(forWritingTo: url)
    }

    func append(_ value: Value) {
        queue.async { [self] in
            do { try handle.write(contentsOf: JSONEncoder().encode(value) + [UInt8(ascii: "\n")]) } catch { failure = failure ?? error }
        }
    }

    func finish() throws {
        try queue.sync {
            try handle.close()
            if let failure { throw failure }
        }
    }
}

public enum Experiment {
    /// Runs one workload under one condition and saves everything. Blocks for the whole run, and
    /// takes the samples on the calling thread.
    /// - Parameters:
    ///   - tail: how long to go on after the measured part.
    ///   - programs: where the workloads were built.
    ///   - prompts: whether Apple's tools may show their warnings.
    ///   - xctrace: how to start it. Tests put a stand-in here.
    public static func perform(
        _ run: PlannedRun, _ configuration: PolicyConfiguration?, warmUp: Int, seconds: Int, tail: Int = 0, quietReadings: [Double],
        programs: URL, files: RunFiles, prompts: Bool = true, xctrace: [String] = ["/usr/bin/xcrun", "xctrace"]
    ) throws {
        let startedAt = Date(), workload = run.condition.workload
        let target = try StackTarget(launching: workload.program, arguments: workload.arguments(seed: run.seed), in: programs)
        let output = try WorkloadOutput(target.output, copyingTo: files.log), monitor = try Monitor(files.readings)
        let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), length = warmUp + seconds + tail
        let tool = try run.condition.tool.map {
            try ToolProcess(xctrace, $0.arguments(pid: target.pid, seconds: length, output: files.trace, prompts: prompts))
        }
        // Does nothing once it has ended, so this is for errors only.
        defer { tool?.stop() }
        var toolPoints: [Disturbance.Point] = []
        var functions = ["?"], points: [Disturbance.Point] = []
        if let configuration {
            let writer = try LineWriter<ProfileWindow>(files.windows)
            let profiler = try StackProfiler(target, policy: configuration, functions: Set(output.log.functions))
            try profiler.run(for: .seconds(length)) { writer.append($0) }
            functions = profiler.functions
            try writer.finish()
        } else {
            for second in 0...length {
                let due = start + UInt64(second) * 1_000_000_000, now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                if due > now { Thread.sleep(forTimeInterval: Double(due - now) / 1e9) }
                let cpu = try target.cpuNanoseconds()
                points.append(.init(uptimeNanoseconds: clock_gettime_nsec_np(CLOCK_UPTIME_RAW), cpuNanoseconds: cpu))
                try tool?.check()
                if let point = tool?.cpu() { toolPoints.append(point) }
            }
        }
        try monitor.stop()
        let measuredFrom = start + UInt64(warmUp) * 1_000_000_000
        // The recording started after the workload, so it is still going on. Saving takes longer.
        var toolRecord = try tool?.finish(
            cpu: toolPoints, from: measuredFrom, to: measuredFrom + UInt64(seconds) * 1_000_000_000,
            seconds: length, patience: Double(length) + 600
        )
        kill(target.pid, SIGKILL)
        try output.finishFile()
        if toolRecord != nil { toolRecord?.samples = try ToolProcess.export(files, functions: output.log.functions, xctrace) }
        let readings: [Monitor.Reading] = try RunFiles.readLines(files.readings)

        var replayMatches: Bool?, profilerShare: Double?
        if let configuration {
            let windows = try files.readWindows()
            points = Disturbance.points(windows)
            let replay = Replay.estimates(windows, configuration, functions: functions.count)
            try files.write(replay.shares)
            replayMatches = replay.matches
            profilerShare = RunRecord.profilerShare(windows)
        }
        let shares = Disturbance.shares(points, from: measuredFrom, seconds: seconds)
        try files.write(RunRecord(
            run: run, configuration: configuration, startedAt: startedAt, quietReadings: quietReadings,
            measuredFrom: measuredFrom, measuredSeconds: seconds, profilerShare: profilerShare, functions: functions, readings: readings,
            targetShares: shares,
            isDisturbed: Disturbance.isDisturbed(shares: shares, thermallyNominal: readings.allSatisfy(\.isThermallyNominal)),
            replayMatches: replayMatches, tool: toolRecord
        ))
        try FileManager.default.removeItem(at: files.readings)
    }
}
