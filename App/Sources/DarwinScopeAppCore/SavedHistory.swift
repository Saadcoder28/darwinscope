import DarwinScopeStore
import DarwinScopeTelemetry
import Foundation
import Observation

/// How far back saved history is shown, and at which detail.
public enum SavedRange: Int, CaseIterable, Identifiable, Sendable {
    case day = 1, week = 7, month = 30

    public var id: Self { self }
    public var duration: TimeInterval { Double(rawValue) * 86_400 }
    /// Ten-second values are kept for a day only.
    public var resolution: HistoryResolution { self == .day ? .tenSeconds : .minute }
}

/// Saves system totals to disk and reads them back. Process names are personal data, so
/// processes are not saved.
@MainActor
@Observable
public final class SavedHistory {
    /// Why the last write failed; nil while saving works.
    public private(set) var problem: String?

    @ObservationIgnored private let store: TelemetryStore
    @ObservationIgnored private let queue: AsyncStream<TelemetrySnapshot>.Continuation
    @ObservationIgnored private var writer: Task<Void, Never>?

    /// Creates the folder if needed.
    public init(folder: URL) throws {
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        var configuration = StoreConfiguration()
        configuration.processLimit = 0
        store = try TelemetryStore(url: folder.appending(path: "history.sqlite"), configuration: configuration)
        // One queue keeps snapshots in order. If the disk stalls, the oldest are lost, not memory.
        let (stream, continuation) = AsyncStream.makeStream(
            of: TelemetrySnapshot.self, bufferingPolicy: .bufferingNewest(60)
        )
        queue = continuation
        writer = Task { [weak self, store] in
            for await snapshot in stream {
                var failure: String?
                do { try await store.record(snapshot) } catch { failure = String(describing: error) }
                self?.report(failure)
            }
        }
    }

    deinit { queue.finish() }

    public func record(_ snapshot: TelemetrySnapshot) { queue.yield(snapshot) }

    /// Writes everything that is waiting. Nothing can be recorded afterwards.
    public func close() async {
        queue.finish()
        await writer?.value
        do { try await store.flush() } catch { report(String(describing: error)) }
    }

    public func points(of metric: SystemMetric, in range: SavedRange, until end: Date = Date()) async throws -> [TimePoint] {
        let start = end.addingTimeInterval(-range.duration)
        return [TimePoint](try await store.history(of: metric, in: start..<end, resolution: range.resolution))
    }

    public func deleteAll() async throws { try await store.deleteAll() }

    /// Assigned only on a change, so that views are not redrawn for every snapshot.
    private func report(_ failure: String?) {
        if problem != failure { problem = failure }
    }
}

extension Array where Element == TimePoint {
    /// Averages at the start of each period. The line breaks where a period is missing.
    public init(_ history: [HistoryPoint]) {
        self.init()
        reserveCapacity(history.count)
        var segment = 0
        for (index, point) in history.enumerated() {
            if index > 0 {
                let step = point.start.timeIntervalSince(history[index - 1].start)
                if step > Double(point.resolution.seconds) * 1.5 { segment += 1 }
            }
            append(TimePoint(id: index, x: point.start, y: point.value.mean, segment: segment))
        }
    }
}
