public enum AxisScale {
    /// Smallest power of two at or above the value, so that quarters of it are round sizes.
    public static func bytes(upTo value: Double) -> ClosedRange<Double> {
        var top = 1_048_576.0
        while top < value, top.isFinite { top *= 2 }
        return 0...(top.isFinite ? top : .greatestFiniteMagnitude)
    }

    /// 1, 2, 4, 8… cores. At least one, so that a quiet process looks quiet.
    public static func cores(upTo value: Double) -> ClosedRange<Double> {
        var top = 1.0
        while top < value, top < 1024 { top *= 2 }
        return 0...top
    }
}
