import Darwin
import DarwinScopeEngine
import Foundation
import notify

/// Apple's profilers, for the comparison in docs/research/native-tools-plan.md. They record only a
/// test program that we launched, by its process ID.
///
/// CPU Profiler is not among them: macOS refuses it the hardware counters, and it records nothing.
public enum NativeTool: String, Sendable, CaseIterable, Codable {
    case timeProfiler = "time-profiler"

    var template: String { "Time Profiler" }

    /// What xctrace posts when a recording has started.
    static let notification = "darwinscope.recording"

    /// - Parameter prompts: whether xctrace may show its warnings. Without them it goes on unasked.
    func arguments(pid: Int32, seconds: Int, output: URL, prompts: Bool) -> [String] {
        ["record", "--template", template, "--attach", "\(pid)", "--time-limit", "\(seconds)s",
         "--notify-tracing-started", Self.notification, "--output", output.path(percentEncoded: false)]
            + (prompts ? [] : ["--no-prompt"])
    }

    /// Saves the samples as XML, one row for each.
    static func exportArguments(trace: URL, to output: URL) -> [String] {
        ["export", "--input", trace.path(percentEncoded: false), "--output", output.path(percentEncoded: false),
         "--xpath", #"/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]"#]
    }

    /// How many samples an export holds. 0 if it names none of the functions, because then the
    /// samples are not from our program or cannot be used.
    static func samples(in export: Data, of functions: [String]) -> Int {
        guard functions.contains(where: { export.range(of: Data("name=\"\($0)\"".utf8)) != nil }) else { return 0 }
        let row = Data("<row>".utf8)
        var count = 0, rest = export[...]
        while let found = rest.range(of: row) {
            count += 1
            rest = rest[found.upperBound...]
        }
        return count
    }
}

public enum NativeToolError: Error, Hashable, CustomStringConvertible {
    case endedBeforeRecording(status: Int32), didNotEnd, exportFailed(status: Int32), noSamples

    public var description: String {
        switch self {
        case .endedBeforeRecording(let status): "xctrace ended with status \(status) before it recorded anything. Its message is above."
        case .didNotEnd: "xctrace did not end and was stopped."
        case .exportFailed(let status): "xctrace could not export its recording, status \(status). Its message is above."
        case .noSamples: "The recording holds no samples of our program's functions."
        }
    }
}

/// How the recording by one of Apple's tools went.
public struct ToolRecord: Sendable, Hashable, Codable {
    /// When the notification arrived. Uptime, like the other times.
    public var recordingStartedAt: UInt64?
    /// When the process ended, after saving.
    public var exitedAt: UInt64
    /// xctrace can fail after saving a usable recording, so the samples decide, not this.
    public var exitStatus: Int32
    /// How many the export holds. A run with too few does not count.
    public var samples = 0
    public var expectedSamples: Int
    /// CPU time of the xctrace process about once a second. System services do part of the work.
    var cpu: [Disturbance.Point]
    /// Until the process ended, so it includes saving.
    public var cpuNanoseconds: UInt64
    /// Whether it recorded the whole measured part. If not, the run does not count.
    public var coversMeasuredPart: Bool

    var isComplete: Bool { coversMeasuredPart && Double(samples) >= 0.9 * Double(expectedSamples) }
}

/// One run of xctrace.
final class ToolProcess: @unchecked Sendable {
    private let process = Process()
    private let queue = DispatchQueue(label: "tool")
    private let ended = DispatchSemaphore(value: 0)
    private let childrenBefore = ToolProcess.childrenNanoseconds()
    private var token: Int32 = -1
    // The queue protects these.
    private var startedAt: UInt64?, exitedAt: UInt64?

    /// - Parameter command: the program and its first arguments.
    init(_ command: [String], _ arguments: [String]) throws {
        let status = notify_register_dispatch(NativeTool.notification, &token, queue) { [weak self] _ in
            let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            if let self, self.startedAt == nil { self.startedAt = now }
        }
        guard status == NOTIFY_STATUS_OK else { throw CocoaError(.featureUnsupported) }
        process.executableURL = URL(filePath: command[0])
        process.arguments = command.dropFirst() + arguments
        // Its messages stay visible. A question in the terminal gets no answer from us.
        process.standardInput = FileHandle.nullDevice
        process.terminationHandler = { [self] _ in
            let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            queue.sync { exitedAt = now }
            ended.signal()
        }
        do { try process.run() } catch {
            // Or the handler would keep this object alive.
            process.terminationHandler = nil
            throw error
        }
    }

    deinit { notify_cancel(token) }

    var recordingStartedAt: UInt64? { queue.sync { startedAt } }

    /// Nil once the process has ended.
    func cpu() -> Disturbance.Point? {
        guard process.isRunning, let reading = CounterReader.read(pid: process.processIdentifier) else { return nil }
        return .init(uptimeNanoseconds: reading.uptimeNanoseconds, cpuNanoseconds: reading.cpuNanoseconds)
    }

    /// Throws if it ended without recording, for example because macOS did not let it attach.
    func check() throws {
        if !process.isRunning, recordingStartedAt == nil { throw NativeToolError.endedBeforeRecording(status: process.terminationStatus) }
    }

    func stop() { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }

    /// Waits until it has saved its recording. No other child process may be collected meanwhile,
    /// because its CPU time would count as the tool's. Call this only once.
    /// - Parameter seconds: the length of the recording. Time Profiler takes a sample every millisecond.
    func finish(cpu: [Disturbance.Point], from: UInt64, to: UInt64, seconds: Int, patience: Double) throws -> ToolRecord {
        guard ended.wait(timeout: .now() + patience) == .success else {
            stop()
            throw NativeToolError.didNotEnd
        }
        process.terminationHandler = nil
        try check()
        let (started, exited) = queue.sync { (startedAt, exitedAt!) }
        return ToolRecord(
            recordingStartedAt: started, exitedAt: exited, exitStatus: process.terminationStatus, expectedSamples: seconds * 1000, cpu: cpu,
            cpuNanoseconds: Self.childrenNanoseconds() - childrenBefore,
            coversMeasuredPart: started.map { $0 <= from } == true && exited >= to
        )
    }

    /// Exports a recording and counts its samples. Throws if there are none.
    static func export(_ files: RunFiles, functions: [String], _ command: [String]) throws -> Int {
        let process = Process()
        process.executableURL = URL(filePath: command[0])
        process.arguments = command.dropFirst() + NativeTool.exportArguments(trace: files.trace, to: files.export)
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw NativeToolError.exportFailed(status: process.terminationStatus) }
        let samples = NativeTool.samples(in: try Data(contentsOf: files.export, options: .mappedIfSafe), of: functions)
        guard samples > 0 else { throw NativeToolError.noSamples }
        return samples
    }

    /// CPU time of the child processes that have ended and been collected.
    private static func childrenNanoseconds() -> UInt64 {
        var usage = rusage()
        getrusage(RUSAGE_CHILDREN, &usage)
        return [usage.ru_utime, usage.ru_stime].reduce(0) { $0 + UInt64($1.tv_sec) * 1_000_000_000 + UInt64($1.tv_usec) * 1000 }
    }
}
