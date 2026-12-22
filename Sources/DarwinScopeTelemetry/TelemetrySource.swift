/// Where snapshots come from. The live engine and the app's mock source both conform.
public protocol TelemetrySource: Sendable {
    var host: HostInfo { get }

    /// Starts sampling. Each call is an independent session that ends when the stream's
    /// consumer stops iterating or its task is cancelled.
    ///
    /// The stream is bounded: a slow consumer loses the oldest unread snapshots, visible as
    /// gaps in `TelemetrySnapshot.sequence`, rather than growing memory.
    func snapshots(configuration: SamplingConfiguration) -> AsyncStream<TelemetrySnapshot>

    /// Inspects one process. Throws `ProcessInspectionError`.
    func inspect(_ process: ProcessIdentity) async throws -> ProcessDetail
}

public struct SamplingConfiguration: Sendable, Hashable, Codable {
    public static let allowedIntervals: ClosedRange<Duration> = .milliseconds(10)...(.seconds(60))

    /// Target time between snapshots, always within `allowedIntervals`.
    public let interval: Duration
    /// Unread snapshots kept for a slow consumer; at least 1.
    public let bufferCapacity: Int

    /// Out-of-range values are clamped.
    public init(interval: Duration = .seconds(1), bufferCapacity: Int = 8) {
        let allowed = Self.allowedIntervals
        self.interval = min(max(interval, allowed.lowerBound), allowed.upperBound)
        self.bufferCapacity = max(bufferCapacity, 1)
    }

    // Decoding goes through the clamping initializer so that stored settings cannot bypass it.
    private enum CodingKeys: String, CodingKey { case interval, bufferCapacity }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            interval: try container.decode(Duration.self, forKey: .interval),
            bufferCapacity: try container.decode(Int.self, forKey: .bufferCapacity)
        )
    }
}

public enum ProcessInspectionError: Error, Sendable, Hashable {
    /// The process has exited, or its PID now belongs to a different process.
    case notRunning
    /// The kernel refused, as it does for other users' processes.
    case permissionDenied
    case systemError(errno: Int32)
}
