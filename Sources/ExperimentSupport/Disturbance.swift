import DarwinScopeEngine

/// Decides whether a run was disturbed, section 7. It sees only the target's CPU time and the
/// thermal state, never what was sampled.
enum Disturbance {
    static let minimumShare = 0.9
    static let toleratedSeconds = 2

    /// CPU time of the target since some moment, at one time.
    struct Point: Sendable, Hashable, Codable {
        var uptimeNanoseconds: UInt64
        var cpuNanoseconds: UInt64
    }

    static func points(_ windows: [ProfileWindow]) -> [Point] {
        guard let first = windows.first else { return [] }
        var points = [Point(uptimeNanoseconds: first.endUptimeNanoseconds - first.durationNanoseconds, cpuNanoseconds: 0)]
        for window in windows {
            points.append(Point(
                uptimeNanoseconds: window.endUptimeNanoseconds,
                cpuNanoseconds: points.last!.cpuNanoseconds + window.targetNanoseconds
            ))
        }
        return points
    }

    /// The target's share of one core in each second, interpolated between the points.
    static func shares(_ points: [Point], from start: UInt64, seconds: Int) -> [Double] {
        guard points.count >= 2 else { return [] }
        var index = 1
        func cpu(at time: UInt64) -> Double {
            while index < points.count - 1, points[index].uptimeNanoseconds < time { index += 1 }
            let before = points[index - 1], after = points[index]
            let part = (Double(time) - Double(before.uptimeNanoseconds)) / Double(after.uptimeNanoseconds - before.uptimeNanoseconds)
            return Double(before.cpuNanoseconds) + min(part, 1) * Double(after.cpuNanoseconds - before.cpuNanoseconds)
        }
        let totals = (0...seconds).map { cpu(at: start + UInt64($0) * 1_000_000_000) }
        return zip(totals.dropFirst(), totals).map { ($0 - $1) / 1e9 }
    }

    static func isDisturbed(shares: [Double], thermallyNominal: Bool) -> Bool {
        !thermallyNominal || shares.count { $0 < minimumShare } > toleratedSeconds
    }
}
