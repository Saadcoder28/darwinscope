import Foundation

public enum Format {
    /// Shown where a value was not measured. Never substitute zero.
    public static let unavailable = "—"

    public static func bytes(_ value: UInt64?) -> String {
        guard let value else { return unavailable }
        return Int64(clamping: value).formatted(.byteCount(style: .memory, spellsOutZero: false))
    }

    public static func bytesPerSecond(_ value: Double?) -> String {
        guard let value, value.isFinite, value >= 0 else { return unavailable }
        let whole = value >= Double(Int64.max) ? Int64.max : Int64(value)
        return whole.formatted(.byteCount(style: .file, spellsOutZero: false)) + "/s"
    }

    /// 0.5 becomes "50.0%".
    public static func percent(_ fraction: Double?, digits: Int = 1) -> String {
        guard let fraction, fraction.isFinite else { return unavailable }
        return fraction.formatted(.percent.precision(.fractionLength(digits)))
    }

    public static func watts(_ value: Double?) -> String {
        guard let value, value.isFinite else { return unavailable }
        return value.formatted(.number.precision(.fractionLength(2))) + " W"
    }

    public static func cpuTime(nanoseconds: UInt64) -> String {
        let hundredths = nanoseconds / 10_000_000
        let seconds = hundredths / 100
        let tail = String(format: "%02d.%02d", Int(seconds % 60), Int(hundredths % 100))
        let hours = seconds / 3600
        let minutes = (seconds / 60) % 60
        return hours > 0
            ? "\(hours):" + String(format: "%02d:", Int(minutes)) + tail
            : "\(minutes):" + tail
    }
}
