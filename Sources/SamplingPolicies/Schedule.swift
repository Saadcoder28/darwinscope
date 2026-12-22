import Darwin

/// Random gaps between samples. An evenly spaced schedule can follow the rhythm of a periodic
/// program and see only part of it.
public enum SampleGap {
    /// Exponentially distributed, so that a sample is equally likely at any moment.
    /// - Parameter uniform: a random number in 0..<1.
    public static func nanoseconds(rate: Double, uniform: Double) -> UInt64 {
        UInt64(-log(1 - uniform) / rate * 1e9)
    }
}

/// Keeps the profiler's own CPU use under a limit, whatever the policy asks for. It sits outside
/// the policies, so that a mistake in one of them cannot run away.
public struct BudgetGuard: Sendable {
    /// Share of one core that sampling may use.
    public let limit: Double
    private static let period: UInt64 = 10_000_000_000
    private var history: [(wall: UInt64, cpu: UInt64, samples: Int)] = []
    private var wall: UInt64 = 0, cpu: UInt64 = 0, samples = 0

    public init(limit: Double) { self.limit = limit }

    /// Adds what one window cost, and forgets windows older than 10 s.
    public mutating func add(wallNanoseconds: UInt64, cpuNanoseconds: UInt64, samples count: Int) {
        history.append((wallNanoseconds, cpuNanoseconds, count))
        wall += wallNanoseconds
        cpu += cpuNanoseconds
        samples += count
        while let first = history.first, wall - first.wall >= Self.period {
            wall -= first.wall
            cpu -= first.cpu
            samples -= first.samples
            history.removeFirst()
        }
    }

    /// The policy's rate, or the highest rate that brings the last 10 s back under the limit.
    public func allowed(_ rate: Double) -> Double {
        guard wall > 0, samples > 0, Double(cpu) > limit * Double(wall) else { return rate }
        let costPerSample = Double(cpu) / Double(samples)
        return min(rate, limit * 1e9 / costPerSample * limit * Double(wall) / Double(cpu))
    }
}
