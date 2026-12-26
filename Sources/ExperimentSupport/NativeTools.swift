import Darwin
import DarwinScopeEngine
import Foundation
import notify

/// Apple's profilers, for the comparison in docs/research/native-tools-plan.md. They record only a
/// test program that we launched, by its process ID.
public enum NativeTool: String, Sendable, CaseIterable, Codable {
    case timeProfiler = "time-profiler", cpuProfiler = "cpu-profiler"

    var template: String { self == .timeProfiler ? "Time Profiler" : "CPU Profiler" }

    /// What xctrace posts when a recording has started.
    static let notification = "darwinscope.recording"

    /// - Parameter prompts: whether xctrace may show its warnings. Without them it goes on unasked.
    func arguments(pid: Int32, seconds: Int, output: URL, prompts: Bool) -> [String] {
        ["record", "--template", template, "--attach", "\(pid)", "--time-limit", "\(seconds)s",
         "--notify-tracing-started", Self.notification, "--output", output.path(percentEncoded: false)]
            + (prompts ? [] : ["--no-prompt"])
    }
}

public enum NativeToolError: Error, Hashable, CustomStringConvertible {
    case endedBeforeRecording(status: Int32), didNotEnd

    public var description: String {
        switch self {
        case .endedBeforeRecording(let status): "xctrace ended with status \(status) before it recorded anything. Its message is above."
        case .didNotEnd: "xctrace did not end and was stopped."
        }
    }
}

/// How the recording by one of Apple's tools went.
public struct ToolRecord: Sendable, Hashable, Codable {
    /// When the notification arrived. Uptime, like the other times.
    public var recordingStartedAt: UInt64?
    /// When the process ended, after saving.
    public var exitedAt: UInt64
    /// xctrace can fail after saving a usable recording, so this decides nothing.
    public var exitStatus: Int32
    /// CPU time of the xctrace process about once a second. System services do part of the work.
    var cpu: [Disturbance.Point]
    /// Until the process ended, so it includes saving.
    public var cpuNanoseconds: UInt64
    /// Whether it recorded the whole measured part. If not, the run does not count.
    public var coversMeasuredPart: Bool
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
    func finish(cpu: [Disturbance.Point], from: UInt64, to: UInt64, patience: Double) throws -> ToolRecord {
        guard ended.wait(timeout: .now() + patience) == .success else {
            stop()
            throw NativeToolError.didNotEnd
        }
        process.terminationHandler = nil
        try check()
        let (started, exited) = queue.sync { (startedAt, exitedAt!) }
        return ToolRecord(
            recordingStartedAt: started, exitedAt: exited, exitStatus: process.terminationStatus, cpu: cpu,
            cpuNanoseconds: Self.childrenNanoseconds() - childrenBefore,
            coversMeasuredPart: started.map { $0 <= from } == true && exited >= to
        )
    }

    /// CPU time of the child processes that have ended and been collected.
    private static func childrenNanoseconds() -> UInt64 {
        var usage = rusage()
        getrusage(RUSAGE_CHILDREN, &usage)
        return [usage.ru_utime, usage.ru_stime].reduce(0) { $0 + UInt64($1.tv_sec) * 1_000_000_000 + UInt64($1.tv_usec) * 1000 }
    }
}
