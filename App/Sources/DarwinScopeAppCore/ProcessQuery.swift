import DarwinScopeTelemetry
import Foundation

/// Which processes to show, and in what order.
public struct ProcessQuery: Sendable, Hashable {
    public enum Scope: String, Sendable, CaseIterable, Identifiable {
        case all, mine, measured
        public var id: Self { self }
    }

    public enum SortKey: String, Sendable, CaseIterable {
        case name, pid, cpu, memory, diskRead, diskWrite, power
    }

    public var search: String
    public var scope: Scope
    public var sortKey: SortKey
    public var ascending: Bool

    public init(
        search: String = "", scope: Scope = .all, sortKey: SortKey = .cpu, ascending: Bool = false
    ) {
        self.search = search
        self.scope = scope
        self.sortKey = sortKey
        self.ascending = ascending
    }

    public func apply(to processes: [ProcessSample], currentUserID: UInt32) -> [ProcessSample] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = processes.filter { process in
            switch scope {
            case .all: break
            case .mine: guard process.userID == currentUserID else { return false }
            case .measured: guard process.metrics.value != nil else { return false }
            }
            return term.isEmpty
                || process.name.localizedStandardContains(term)
                || String(process.identity.pid) == term
                || process.executablePath?.localizedStandardContains(term) == true
        }
        return sorted(matching)
    }

    private func sorted(_ processes: [ProcessSample]) -> [ProcessSample] {
        switch sortKey {
        case .name:
            return processes.sorted { lhs, rhs in
                switch lhs.name.localizedStandardCompare(rhs.name) {
                case .orderedAscending: ascending
                case .orderedDescending: !ascending
                case .orderedSame: Self.identityOrder(lhs, rhs)
                }
            }
        case .pid:
            return processes.sorted {
                ascending ? Self.identityOrder($0, $1) : Self.identityOrder($1, $0)
            }
        case .cpu: return sorted(processes) { $0.cpuUsage }
        case .memory: return sorted(processes) { Double($0.physicalFootprintBytes) }
        case .diskRead: return sorted(processes) { $0.diskReadBytesPerSecond }
        case .diskWrite: return sorted(processes) { $0.diskWriteBytesPerSecond }
        case .power: return sorted(processes) { $0.powerWatts }
        }
    }

    /// Unmeasured processes go last in both directions: an unknown value is neither the
    /// largest nor the smallest. Ties fall back to the PID so that rows do not jump around.
    private func sorted(
        _ processes: [ProcessSample], by value: (ProcessMetrics) -> Double?
    ) -> [ProcessSample] {
        processes
            .map { (process: $0, value: $0.metrics.value.flatMap(value)) }
            .sorted { lhs, rhs in
                switch (lhs.value, rhs.value) {
                case let (l?, r?) where l != r: ascending ? l < r : l > r
                case (.some, nil): true
                case (nil, .some): false
                default: Self.identityOrder(lhs.process, rhs.process)
                }
            }
            .map(\.process)
    }

    private static func identityOrder(_ lhs: ProcessSample, _ rhs: ProcessSample) -> Bool {
        (lhs.identity.pid, lhs.identity.startTimeMicroseconds)
            < (rhs.identity.pid, rhs.identity.startTimeMicroseconds)
    }
}
