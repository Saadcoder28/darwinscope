import DarwinScopeEngine
import Foundation

/// What a workload says about itself. See WorkloadSupport.h for the format.
public struct WorkloadLog: Sendable, Hashable, Codable {
    /// What was really done from the start of a phase until some moment in it.
    public struct Total: Sendable, Hashable, Codable {
        public var uptimeNanoseconds: UInt64
        /// By function, in the order of `functions`.
        public var cpuNanoseconds: [Double]
        /// Units of work done by each function. A unit is the same work in every run.
        public var units: [Double]
        public var clockReadings: Double
    }

    public struct Phase: Sendable, Hashable, Codable {
        public var begin: UInt64
        /// The share of time each function was meant to get.
        public var intended: [Double]
        /// About one per second. The last one covers the whole phase if it finished.
        public var totals: [Total] = []
        public var isFinished = false
    }

    public private(set) var functions: [String] = []
    /// What one reading of the CPU clock costs.
    public private(set) var clockNanoseconds = 0.0
    /// Calibrated CPU time of one unit of each function. Differs a little between launches.
    public private(set) var unitNanoseconds: [Double] = []
    public private(set) var phases: [Phase] = []

    /// Skips incomplete lines, which a killed workload can leave at the end.
    public init(_ text: String) {
        guard let end = text.lastIndex(of: "\n") else { return }
        for line in text[..<end].split(separator: "\n") {
            let fields = line.split(separator: " ").dropFirst()
            let numbers = fields.compactMap { Double($0) }, count = functions.count
            switch line.prefix(while: { $0 != " " }) {
            case "functions": functions = fields.map(String.init)
            case "clock" where numbers.count == 1: clockNanoseconds = numbers[0]
            case "unit" where numbers.count == count: unitNanoseconds = numbers
            case "begin" where numbers.count == 2 + count:
                phases.append(Phase(begin: UInt64(numbers[1]), intended: numbers.dropFirst(2).map { $0 / 1e6 }))
            case let event where (event == "total" || event == "end") && numbers.count == 3 + 2 * count && !phases.isEmpty:
                phases[phases.count - 1].totals.append(Total(
                    uptimeNanoseconds: UInt64(numbers[1]), cpuNanoseconds: Array(numbers[2..<2 + count]),
                    units: Array(numbers[2 + count..<2 + 2 * count]), clockReadings: numbers[2 + 2 * count]
                ))
                phases[phases.count - 1].isFinished = event == "end"
            default: break
            }
        }
    }
}

extension WorkloadLog.Phase {
    /// Over the windows that lie completely inside the logged part of the phase. Nil if there are
    /// none, or on a virtual machine, which counts nothing.
    public func instructionsPerCycle(in windows: [ProfileWindow]) -> Double? {
        guard let end = totals.last?.uptimeNanoseconds else { return nil }
        let inside = windows.filter {
            $0.endUptimeNanoseconds - $0.durationNanoseconds >= begin && $0.endUptimeNanoseconds <= end
        }
        let cycles = inside.reduce(0) { $0 + $1.cycles }
        return cycles == 0 ? nil : Double(inside.reduce(0) { $0 + $1.instructions }) / Double(cycles)
    }
}

/// Reads a workload's output on its own thread, so that the workload never waits for a full pipe.
public final class WorkloadOutput: @unchecked Sendable {
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)
    // Protected by the lock.
    private var data: Data

    /// Waits for the first lines, which name the functions.
    public init(_ handle: FileHandle) {
        data = handle.availableData
        Thread.detachNewThread { [self] in
            while case let more = handle.availableData, !more.isEmpty { lock.withLock { data += more } }
            done.signal()
        }
    }

    /// What has been logged so far.
    public var log: WorkloadLog { WorkloadLog(text) }
    public var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }

    /// The whole log. Waits for the workload to exit, so end it first. Call this only once.
    public func finish() -> WorkloadLog {
        done.wait()
        return log
    }
}
