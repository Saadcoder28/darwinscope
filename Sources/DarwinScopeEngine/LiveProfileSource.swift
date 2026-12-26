import DarwinScopeTelemetry
import Foundation
import SamplingPolicies
import Synchronization
#if compiler(>=6.4)
import Runtime
#endif

/// Profiles programs on this Mac that hand over access to themselves, see `StackTarget`.
public struct LiveProfileSource: ProfileSource {
    private let onOutput: @Sendable (Data) -> Void

    /// - Parameter onOutput: gets what the program prints, on a thread of its own.
    public init(onOutput: @escaping @Sendable (Data) -> Void = { _ in }) { self.onOutput = onOutput }

    public func profile(_ request: ProfileRequest) -> AsyncThrowingStream<ProfileReport, any Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: ProfileReport.self, bufferingPolicy: .bufferingNewest(1))
        let stop = StopFlag()
        continuation.onTermination = { _ in stop.set() }
        // Sampling blocks and needs exact timing, so it gets a thread and not a task.
        let thread = Thread { [onOutput] in
            do {
                try Self.run(request, stop: stop, onOutput: onOutput) { continuation.yield($0) }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        thread.name = "DarwinScope sampling"
        thread.qualityOfService = .userInitiated
        thread.start()
        return stream
    }

    private static func run(
        _ request: ProfileRequest, stop: StopFlag, onOutput: @escaping @Sendable (Data) -> Void,
        report: (ProfileReport) -> Void
    ) throws(ProfilingError) {
        let policy = policy(for: request.method)
        var summary = ProfileSummary(policy.kind), names: [Int: String] = [:], profiler: StackProfiler?
        func send(_ ending: ProfileReport.Ending?) {
            report(summary.report(program: request.program.lastPathComponent, method: request.method, ending: ending) { number in
                // Number 0 stands for no known function.
                guard number > 0, let profiler else { return nil }
                if let name = names[number] { return name }
                let name = readableName(profiler.functions[number])
                names[number] = name
                return name
            })
        }
        do {
            let target = try StackTarget(launching: request.program, arguments: request.arguments)
            read(target.output, onOutput)
            let running = try StackProfiler(target, policy: policy)
            running.isStopped = { stop.isSet }
            profiler = running
            var next: UInt64 = 1_000_000_000
            try running.run(for: .seconds(request.seconds)) { window in
                summary.add(window, estimate: running.policy.profile)
                guard summary.wallNanoseconds >= next else { return }
                next = summary.wallNanoseconds + 1_000_000_000
                send(nil)
            }
            send(.timeUp)
        } catch {
            switch error {
            case .targetExited: send(.programEnded)
            case .launchFailed(let errno): throw .launchFailed(errno: errno)
            case .notCooperating: throw .notCooperating
            case .symbolsUnavailable: throw .symbolsUnavailable
            case .systemError(let mach): throw .systemError(mach: mach)
            }
        }
    }

    static func policy(for method: SamplingMethod) -> PolicyConfiguration {
        switch method {
        case .adaptive:
            var configuration = PolicyConfiguration(kind: .targetCounters)
            // As evaluated at the middle budget: half of the baseline's 50 samples per second. The
            // default of 10 is too slow to notice changes that the counters miss.
            configuration.minimumRate = 25
            return configuration
        case .fixed(let rate): return PolicyConfiguration(kind: .fixedSegments, fixedRate: rate)
        }
    }

    /// Passes on everything the program prints. Without a reader it would stop once the pipe is full.
    private static func read(_ handle: FileHandle, _ onOutput: @escaping @Sendable (Data) -> Void) {
        Thread.detachNewThread {
            // A pool for each turn, or the buffers would pile up until the thread ends.
            while autoreleasepool(invoking: {
                let data = handle.availableData
                if !data.isEmpty { onOutput(data) }
                return !data.isEmpty
            }) {}
        }
    }

    /// Swift names as in source code, where the system can translate them. Other names unchanged.
    static func readableName(_ symbol: String) -> String {
        #if compiler(>=6.4)
        if #available(macOS 27, *), symbol.hasPrefix("$s") { return (try? demangle(symbol)) ?? symbol }
        #endif
        return symbol
    }
}

private final class StopFlag: Sendable {
    private let value = Atomic(false)
    var isSet: Bool { value.load(ordering: .relaxed) }
    func set() { value.store(true, ordering: .relaxed) }
}
