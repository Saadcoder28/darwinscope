public enum AxisScale {
    /// 1, 2, 4, 8, 10, 20… thousand bytes per second, so that a quarter is a round number too.
    public static func traffic(upTo value: Double) -> ClosedRange<Double> {
        var decade = 1000.0
        while decade < 1e15 {
            for step in [1.0, 2, 4, 8] where step * decade >= value { return 0...(step * decade) }
            decade *= 10
        }
        return 0...max(value.isFinite ? value : decade, decade)
    }

    /// Smallest power of two at or above the value, so that quarters of it are round sizes.
    public static func bytes(upTo value: Double) -> ClosedRange<Double> {
        var top = 1_048_576.0
        while top < value, top.isFinite { top *= 2 }
        return 0...(top.isFinite ? top : .greatestFiniteMagnitude)
    }

    /// 0.4%, 0.8%, 1.6%… of one core, so that a small overhead is still readable.
    public static func overhead(upTo value: Double) -> ClosedRange<Double> {
        var top = 0.004
        while top < value, top < 1024 { top *= 2 }
        return 0...top
    }

    /// 1, 2, 4, 8… cores. At least one, so that a quiet process looks quiet.
    public static func cores(upTo value: Double) -> ClosedRange<Double> {
        var top = 1.0
        while top < value, top < 1024 { top *= 2 }
        return 0...top
    }

    /// 50, 100, 200, 400… samples per second.
    public static func rate(upTo value: Double) -> ClosedRange<Double> {
        var top = 50.0
        while top < value, top < 1_000_000 { top *= 2 }
        return 0...top
    }
}
