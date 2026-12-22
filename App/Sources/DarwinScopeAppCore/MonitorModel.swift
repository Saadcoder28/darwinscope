import DarwinScopeTelemetry
import Foundation
import Observation

/// Owns the sampling session and everything the views show.
@MainActor
@Observable
public final class MonitorModel {
    public enum Status: Sendable, Hashable {
        case paused, running
        /// The source closed its stream without being asked to.
        case ended
    }

    public let host: HostInfo
    public private(set) var status: Status = .paused
    public private(set) var latest: TelemetrySnapshot?
    public private(set) var history: TelemetryHistory
    public private(set) var interval: Duration
    /// Last known sample of the selected process. Outlives the process, so the inspector can
    /// still show what it did.
    public private(set) var selectedSample: ProcessSample?

    public var selection: ProcessIdentity? {
        didSet {
            guard selection != oldValue else { return }
            selectedSample = sample(for: selection)
        }
    }

    /// Nil when nothing is saved to disk.
    public let savedHistory: SavedHistory?

    @ObservationIgnored private let source: any TelemetrySource
    @ObservationIgnored private let inspectionPolicy: InspectionPolicy
    @ObservationIgnored private var session: Task<Void, Never>?

    public init(
        source: any TelemetrySource,
        interval: Duration = .seconds(1),
        history: TelemetryHistory = TelemetryHistory(),
        inspectionPolicy: InspectionPolicy = .nothing,
        savedHistory: SavedHistory? = nil
    ) {
        self.savedHistory = savedHistory
        self.source = source
        self.inspectionPolicy = inspectionPolicy
        self.interval = SamplingConfiguration(interval: interval).interval
        self.history = history
        host = source.host
    }

    deinit { session?.cancel() }

    public var isSelectionRunning: Bool { sample(for: selection) != nil }

    public func start() {
        guard status != .running else { return }
        status = .running
        history.markGap()
        let stream = source.snapshots(configuration: SamplingConfiguration(interval: interval))
        session = Task { [weak self] in
            for await snapshot in stream {
                // A cancelled session may still hold buffered snapshots; a new one may
                // already be running, so they must not be recorded.
                guard !Task.isCancelled else { return }
                self?.receive(snapshot)
            }
            guard !Task.isCancelled else { return }
            self?.status = .ended
        }
    }

    public func pause() {
        session?.cancel()
        session = nil
        status = .paused
    }

    public func setInterval(_ newValue: Duration) {
        let clamped = SamplingConfiguration(interval: newValue).interval
        guard clamped != interval else { return }
        interval = clamped
        guard status == .running else { return }
        pause()
        start()
    }

    public func canInspect(_ process: ProcessSample) -> Bool {
        inspectionPolicy.allows(process)
    }

    /// Reads one process in detail. Refuses before reaching the source if the policy says no.
    public func inspect(_ process: ProcessSample) async throws -> ProcessDetail {
        guard canInspect(process) else { throw InspectionNotAllowed() }
        return try await source.inspect(process.identity)
    }

    func receive(_ snapshot: TelemetrySnapshot) {
        latest = snapshot
        history.append(snapshot, keeping: selection)
        savedHistory?.record(snapshot)
        if let sample = sample(for: selection) { selectedSample = sample }
    }

    private func sample(for identity: ProcessIdentity?) -> ProcessSample? {
        guard let identity else { return nil }
        return latest?.processes.first { $0.identity == identity }
    }
}
