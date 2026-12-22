/// One plotted value of a series.
public struct ChartPoint<X: Comparable & Sendable & Hashable>: Sendable, Hashable, Identifiable {
    public var id: Int
    public var x: X
    public var y: Double
    public var segment: Int

    public init(id: Int, x: X, y: Double, segment: Int) {
        self.id = id
        self.x = x
        self.y = y
        self.segment = segment
    }
}

public enum Downsampling {
    /// Reduces a series by keeping the lowest and highest point of each bucket. Averaging
    /// would hide short spikes, which are what a profiler is used to find. Every returned
    /// point is a measured one. Segments are reduced separately, so gaps survive; each keeps
    /// at least one bucket, so many short segments can exceed `limit`.
    public static func minMax<X>(_ points: [ChartPoint<X>], limit: Int) -> [ChartPoint<X>] {
        guard limit >= 2, points.count > limit else { return points }
        let bucketSize = max(2, (points.count * 2 + limit - 1) / limit)
        var result: [ChartPoint<X>] = []
        result.reserveCapacity(limit + 2)
        var start = 0
        while start < points.count {
            var end = start
            var low = start
            var high = start
            while end < points.count, end - start < bucketSize,
                  points[end].segment == points[start].segment {
                if points[end].y < points[low].y { low = end }
                if points[end].y > points[high].y { high = end }
                end += 1
            }
            result.append(points[min(low, high)])
            if low != high { result.append(points[max(low, high)]) }
            start = end
        }
        return result
    }
}
