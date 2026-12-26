import AppKit
import Darwin
import DarwinScopeEngine
import Foundation

/// What `dscope` and the app cost the Mac themselves. Each runs as a process of its own and is
/// watched from outside, so everything it does counts: collecting, storing, formatting, drawing.
/// Work that macOS does for it in other processes, such as putting windows on the screen, does not.
public enum OwnCost {
    public enum Condition: String, Sendable, CaseIterable, Codable {
        case dscope1s = "dscope-1s"
        case dscope250ms = "dscope-250ms"
        case dscope100ms = "dscope-100ms"
        case dscopeSaving = "dscope-saving"
        case dscopeProfile = "dscope-profile"
        /// The window in front, on the screen that the app opens with.
        case appVisible = "app-visible"
        /// The same with the process table, which has the most to draw.
        case appProcesses = "app-processes"
        case appHidden = "app-hidden"

        var isApp: Bool { self == .appVisible || self == .appProcesses || self == .appHidden }

        /// - Parameter scratch: a directory for what the program saves. It holds process names, so
        ///   it is removed after the run.
        func arguments(scratch: URL) -> [String] {
            func path(_ name: String) -> String { scratch.appending(path: name).path(percentEncoded: false) }
            return switch self {
            case .dscope1s: ["--interval", "1000"]
            case .dscope250ms: ["--interval", "250"]
            case .dscope100ms: ["--interval", "100"]
            case .dscopeSaving: ["--interval", "1000", "--save", path("history.sqlite")]
            case .dscopeProfile: ["profile", "--seconds", "3600", "AlgorithmWorkload", "9301"]
            case .appVisible, .appHidden: ["--history-folder", path("history")]
            case .appProcesses: ["--history-folder", path("history"), "--screen", "processes"]
            }
        }
    }

    /// Three rounds of every condition. Each round starts at another one, so that a slow change of
    /// the Mac does not always hit the same.
    public static func plan(rounds: Int, app: Bool) -> [(id: String, condition: Condition)] {
        let conditions = Condition.allCases.filter { app || !$0.isApp }
        return (0..<rounds).flatMap { round in
            conditions.indices.map { index in
                let condition = conditions[(index + round * 2) % conditions.count]
                return (String(format: "%02d-%@", round + 1, condition.rawValue), condition)
            }
        }
    }

    /// Counters of one process at one moment. Times and counts are since it started.
    public struct Reading: Sendable, Hashable, Codable {
        public var uptimeNanoseconds: UInt64
        public var cpuNanoseconds: UInt64
        public var energyNanojoules: UInt64
        /// Times the process woke an idle processor.
        public var wakeups: UInt64
        public var diskWrittenBytes: UInt64
        public var footprintBytes: UInt64
        public var threads: Int
        /// Open files, sockets and the like.
        public var descriptors: Int
        /// Share of all cores in use by the whole Mac since the reading before.
        public var systemLoad = 0.0
        public var memoryPressureLevel: Int32?
        public var isThermallyNominal = true

        public init?(pid: Int32) {
            var info = rusage_info_v6(), task = proc_taskinfo()
            let status = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
            }
            let size = Int32(MemoryLayout<proc_taskinfo>.size)
            guard status == 0, let counters = CounterReader.read(pid: pid),
                  proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, size) == size else { return nil }
            var files = [proc_fdinfo](repeating: proc_fdinfo(), count: 4096)
            let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &files, Int32(files.count * MemoryLayout<proc_fdinfo>.stride))
            uptimeNanoseconds = counters.uptimeNanoseconds
            cpuNanoseconds = counters.cpuNanoseconds
            energyNanojoules = info.ri_energy_nj
            wakeups = info.ri_pkg_idle_wkups
            diskWrittenBytes = info.ri_diskio_byteswritten
            footprintBytes = info.ri_phys_footprint
            threads = Int(task.pti_threadnum)
            descriptors = Int(max(bytes, 0)) / MemoryLayout<proc_fdinfo>.stride
        }

        init(uptimeNanoseconds: UInt64, cpuNanoseconds: UInt64, energyNanojoules: UInt64 = 0, footprintBytes: UInt64) {
            self.uptimeNanoseconds = uptimeNanoseconds
            self.cpuNanoseconds = cpuNanoseconds
            self.energyNanojoules = energyNanojoules
            self.footprintBytes = footprintBytes
            (wakeups, diskWrittenBytes, threads, descriptors) = (0, 0, 1, 3)
        }
    }

    /// Everything about one run. Holds no names but the condition's.
    public struct Record: Sendable, Codable {
        public var condition: Condition
        public var startedAt: Date
        public var quietReadings: [Double]
        /// The measured part starts at the first and ends at the last.
        public var readings: [Reading]

        public init(condition: Condition, startedAt: Date, quietReadings: [Double], readings: [Reading] = []) {
            self.condition = condition
            self.startedAt = startedAt
            self.quietReadings = quietReadings
            self.readings = readings
        }

        /// CPU time over wall time, one core being 1.
        public var cpuShare: Double { rate(\.cpuNanoseconds) }
        public var watts: Double { rate(\.energyNanojoules) }
        public var wakeupsPerSecond: Double { rate(\.wakeups) * 1e9 }
        public var medianFootprintBytes: Double { median(readings.map { Double($0.footprintBytes) }) }

        private func rate(_ counter: KeyPath<Reading, UInt64>) -> Double {
            guard let first = readings.first, let last = readings.last, last.uptimeNanoseconds > first.uptimeNanoseconds else { return 0 }
            return Double(last[keyPath: counter] - first[keyPath: counter]) / Double(last.uptimeNanoseconds - first.uptimeNanoseconds)
        }
    }

    /// Whether memory use keeps growing once caches, charts and other buffers are full.
    public struct Growth: Sendable, Hashable, Codable {
        /// How long that takes. The app keeps an hour of readings in memory at one per second.
        public static let settlingSeconds = 75 * 60
        /// Medians of the first and the last third of the time after that.
        public var early: Double
        public var late: Double
        /// Fixed before the first long run: more than 1 MiB and more than 2%.
        public var isGrowing: Bool { late - early > max(1_048_576, 0.02 * early) }

        /// - Parameter settling: the number of values to leave out at the start.
        /// - Returns: nil with too few values to tell.
        public init?(_ values: [Double], settling: Int) {
            let settled = values.dropFirst(settling), third = settled.count / 3
            guard third > 0 else { return nil }
            early = median(settled.prefix(third))
            late = median(settled.suffix(third))
        }
    }

    /// A program under measurement. Ends it, and everything it saved, when released.
    public final class Subject {
        public let condition: Condition
        private let process = Process()
        private let scratch: URL

        /// - Parameters:
        ///   - programs: where `dscope` was built.
        ///   - app: the app's executable, inside its bundle.
        public init(_ condition: Condition, programs: URL, app: URL?) throws {
            self.condition = condition
            scratch = FileManager.default.temporaryDirectory.appending(path: "OwnCost-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard let program = condition.isApp ? app : programs.appending(path: "dscope") else { throw OwnCostError.noApp }
            process.executableURL = program
            process.arguments = condition.arguments(scratch: scratch)
            // The text is still produced and written, but process names go nowhere.
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
        }

        deinit {
            if process.isRunning { process.terminate() }
            // The app saves its history before it quits.
            for _ in 0..<50 where process.isRunning { usleep(100_000) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            try? FileManager.default.removeItem(at: scratch)
        }

        /// Brings the app into the state that the condition asks for, once it has started.
        public func arrange() throws {
            guard condition.isApp else { return }
            guard let app = NSRunningApplication(processIdentifier: process.processIdentifier) else { throw OwnCostError.ended(condition) }
            if condition == .appHidden { app.hide() }
            usleep(500_000)
            guard app.isHidden == (condition == .appHidden) else { throw OwnCostError.wrongState(condition) }
        }

        public func read() throws -> Reading {
            guard process.isRunning, let reading = Reading(pid: process.processIdentifier) else { throw OwnCostError.ended(condition) }
            return reading
        }
    }

    /// Reads the subjects at a fixed interval, first at once and last when the time is up.
    public static func watch(_ subjects: [Subject], seconds: Int, every interval: Int, onReading: (Int, Reading) throws -> Void) throws {
        var load = SystemLoad()
        let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        for second in stride(from: 0, through: seconds, by: interval) {
            Clock.wait(until: start + UInt64(second) * 1_000_000_000)
            let busy = second == 0 ? 0 : load.next()
            for (index, subject) in subjects.enumerated() {
                var reading = try subject.read()
                reading.systemLoad = busy
                reading.memoryPressureLevel = MachineState.memoryPressureLevel
                reading.isThermallyNominal = MachineState.isThermallyNominal
                try onReading(index, reading)
            }
        }
    }
}

public enum OwnCostError: Error, CustomStringConvertible {
    case noApp, ended(OwnCost.Condition), wrongState(OwnCost.Condition)

    public var description: String {
        switch self {
        case .noApp: "The app's conditions need --app <executable in the app's bundle>."
        case .ended(let condition): "\(condition.rawValue) ended by itself."
        case .wrongState(let condition): "\(condition.rawValue): the app could not be shown or hidden as asked."
        }
    }
}

private func median(_ values: some Collection<Double>) -> Double {
    let sorted = values.sorted()
    guard !sorted.isEmpty else { return 0 }
    return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
}
