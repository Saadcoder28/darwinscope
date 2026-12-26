import DarwinScopeTelemetry

/// The findings as they were listed when the pointer reached them, so that rows and buttons keep
/// their place while someone is about to click. Values still update; new findings only count.
public struct HeldFindings: Sendable {
    private let ongoing: [Finding]
    private let ended: [Finding]

    public init(_ findings: [Finding]) {
        ongoing = findings.filter(\.isOngoing)
        ended = findings.filter { !$0.isOngoing }
    }

    public struct Rows: Sendable {
        public let ongoing: [Finding]
        public let ended: [Finding]
        /// How many current findings are not listed because they appeared after the hold began.
        public let newCount: Int
    }

    /// A finding that has ended since stays in its row, and shows when it ended.
    public func rows(latest: [Finding]) -> Rows {
        let current = Dictionary(latest.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let held = Set((ongoing + ended).map(\.id))
        return Rows(
            ongoing: ongoing.map { current[$0.id] ?? $0 },
            ended: ended.map { current[$0.id] ?? $0 },
            newCount: current.keys.count { !held.contains($0) }
        )
    }
}
