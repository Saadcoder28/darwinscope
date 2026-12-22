import DarwinScopeTelemetry

/// Telemetry from the Mac this process is running on.
public struct LiveTelemetrySource: TelemetrySource {
    public let host: HostInfo

    public init() { host = HostReader.read() }

    public func snapshots(configuration: SamplingConfiguration) -> AsyncStream<TelemetrySnapshot> {
        let host = host
        return AsyncStream(bufferingPolicy: .bufferingNewest(configuration.bufferCapacity)) { continuation in
            let task = Task.detached(priority: .utility) {
                var sampler = Sampler(host: host)
                await Self.tick(every: configuration.interval) { continuation.yield(sampler.collect()) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func inspect(_ process: ProcessIdentity) async throws -> ProcessDetail {
        try ProcessInspector.inspect(process)
    }

    /// Runs `body` on a fixed schedule until the task is cancelled. Deadlines are multiples of
    /// the interval from the start, so the time `body` takes does not accumulate as drift.
    /// Deadlines that have already passed are skipped, not run in a burst.
    static func tick(every interval: Duration, _ body: () -> Void) async {
        let clock = SuspendingClock()
        var deadline = clock.now
        while !Task.isCancelled {
            body()
            deadline = nextDeadline(after: deadline, now: clock.now, interval: interval)
            do { try await clock.sleep(until: deadline) } catch { return }
        }
    }

    static func nextDeadline(
        after deadline: SuspendingClock.Instant, now: SuspendingClock.Instant, interval: Duration
    ) -> SuspendingClock.Instant {
        let next = deadline.advanced(by: interval)
        guard next <= now else { return next }
        let missed = (deadline.duration(to: now) / interval).rounded(.down)
        return deadline.advanced(by: interval * (Int(missed) + 1))
    }
}
