import Foundation

public typealias TimePoint = ChartPoint<Date>

extension Array where Element == TimePoint {
    /// Skips points where the value was not measured, and breaks the line there.
    public init<Source>(
        _ source: [Source],
        id: (Source) -> Int,
        date: (Source) -> Date,
        segment: (Source) -> Int,
        value: (Source) -> Double?
    ) {
        self.init()
        reserveCapacity(source.count)
        var breaks = 0
        var missing = false
        for item in source {
            guard let y = value(item) else {
                missing = true
                continue
            }
            if missing, !isEmpty { breaks += 1 }
            missing = false
            append(TimePoint(id: id(item), x: date(item), y: y, segment: segment(item) + breaks))
        }
    }

    public init(_ source: [SystemPoint], value: (SystemPoint) -> Double?) {
        self.init(source, id: \.id, date: \.date, segment: \.segment, value: value)
    }

    public init(_ source: [ProcessPoint], value: (ProcessPoint) -> Double?) {
        self.init(source, id: \.id, date: \.date, segment: \.segment, value: value)
    }

    /// Byte counts as plottable values. Written out because `.map(Double.init)` on a `UInt64`
    /// can pick `Double(bitPattern:)`, which turns gigabytes into almost zero.
    public init(_ source: [SystemPoint], bytes: (SystemPoint) -> UInt64?) {
        self.init(source, value: { point in bytes(point).map { Double($0) } })
    }

    public init(_ source: [ProcessPoint], bytes: (ProcessPoint) -> UInt64?) {
        self.init(source, value: { point in bytes(point).map { Double($0) } })
    }

    /// The point closest in time. Expects points in time order.
    public func nearest(to date: Date) -> TimePoint? {
        guard !isEmpty else { return nil }
        var low = 0
        var high = count
        while low < high {
            let middle = (low + high) / 2
            if self[middle].x < date { low = middle + 1 } else { high = middle }
        }
        if low == 0 { return first }
        if low == count { return last }
        let before = self[low - 1]
        let after = self[low]
        return date.timeIntervalSince(before.x) <= after.x.timeIntervalSince(date) ? before : after
    }
}
