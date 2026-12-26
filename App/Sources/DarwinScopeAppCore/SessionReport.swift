import DarwinScopeTelemetry
import Foundation

/// What one session measured, for sharing or for analysis elsewhere. Missing values stay
/// missing: they are left out of the JSON and out of every statistic.
public struct SessionReport: Sendable, Codable, Hashable {
    /// Each reading counts the same, whatever interval it was taken at.
    public struct Statistics: Sendable, Codable, Hashable {
        public var count: Int
        public var minimum: Double
        public var median: Double
        public var mean: Double
        public var percentile95: Double
        public var maximum: Double

        /// Nil without any values. Percentiles are actual readings (nearest rank).
        init?(_ values: [Double]) {
            let sorted = values.filter(\.isFinite).sorted()
            guard let first = sorted.first, let last = sorted.last else { return nil }
            func rank(_ fraction: Double) -> Double {
                sorted[min(max(Int((fraction * Double(sorted.count)).rounded(.up)) - 1, 0), sorted.count - 1)]
            }
            count = sorted.count
            minimum = first
            median = rank(0.5)
            mean = sorted.reduce(0, +) / Double(sorted.count)
            percentile95 = rank(0.95)
            maximum = last
        }
    }

    public struct Reading: Sendable, Codable, Hashable {
        public var date: Date
        /// Changes where readings are missing in between.
        public var segment: Int
        public var cpuBusy: Double?
        public var memoryUsedBytes: UInt64?
        public var swapUsedBytes: UInt64?
        public var pressure: MemoryPressure?
        public var receivedBytesPerSecond: Double?
        public var sentBytesPerSecond: Double?
        public var overheadFraction: Double?
    }

    public struct Process: Sendable, Codable, Hashable {
        public var pid: Int32
        public var name: String
        /// Cores in use, over the readings still held for this process.
        public var cpuUsage: Statistics
        public var footprintBytes: Statistics?
    }

    public static let currentVersion = 1

    public var version = currentVersion
    public var created: Date
    /// True for invented data.
    public var isSampleData: Bool
    public var host: HostInfo
    public var intervalSeconds: Double
    /// Shares of all cores, 0...1.
    public var cpuBusy: Statistics?
    public var memoryUsedBytes: Statistics?
    public var swapUsedBytes: Statistics?
    /// Network traffic over all adapters.
    public var receivedBytesPerSecond: Statistics?
    public var sentBytesPerSecond: Statistics?
    /// Share of one core spent collecting. Drawing the app is not included.
    public var overheadFraction: Statistics?
    /// Nil when they were left out, because their names are personal data.
    public var processes: [Process]?
    public var readings: [Reading]

    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public func markdown() -> String {
        var lines = ["# DarwinScope session report", ""]
        if isSampleData { lines += ["**Sample data. These numbers are invented, not measured.**", ""] }
        lines.append("- Created: \(created.formatted(.iso8601))")
        if let first = readings.first, let last = readings.last {
            lines.append("- Readings: \(readings.count), from \(first.date.formatted(.iso8601)) to \(last.date.formatted(.iso8601))")
            let gaps = Set(readings.map(\.segment)).count - 1
            if gaps > 0 { lines.append("- Interruptions: \(gaps)") }
        } else {
            lines.append("- Readings: none")
        }
        lines += [
            "- Interval when exported: \(intervalSeconds.formatted()) s",
            "- Mac: \(host.chipName), \(host.logicalCoreCount) cores, \(Format.bytes(host.physicalMemoryBytes)), macOS \(host.osVersion)",
            "",
            "| Measure | Lowest | Median | Mean | 95th percentile | Highest |",
            "| --- | ---: | ---: | ---: | ---: | ---: |",
            row("CPU, share of all cores", cpuBusy) { Format.percent($0) },
            row("Memory used", memoryUsedBytes, Self.bytes),
            row("Swap used", swapUsedBytes, Self.bytes),
            row("Network received", receivedBytesPerSecond) { Format.bytesPerSecond($0) },
            row("Network sent", sentBytesPerSecond) { Format.bytesPerSecond($0) },
            row("Collection cost, share of one core", overheadFraction) { Format.percent($0, digits: 2) },
        ]
        if let processes {
            lines += [
                "", "## Busiest processes still running", "",
                "| Process | PID | Mean CPU | Highest CPU | Highest memory | Readings |",
                "| --- | ---: | ---: | ---: | ---: | ---: |",
            ]
            lines += processes.map { process in
                "| \(Self.escaped(process.name)) | \(process.pid) | \(Format.percent(process.cpuUsage.mean)) | \(Format.percent(process.cpuUsage.maximum)) | \(process.footprintBytes.map { Self.bytes($0.maximum) } ?? Format.unavailable) | \(process.cpuUsage.count) |"
            }
            lines += ["", "For processes, 100% is one core."]
        }
        lines += [
            "", "Each reading counts equally. Every value describes the interval before it, so events between readings can be missed.", "",
        ]
        return lines.joined(separator: "\n")
    }

    private func row(_ name: String, _ statistics: Statistics?, _ format: (Double) -> String) -> String {
        let values = statistics.map { [$0.minimum, $0.median, $0.mean, $0.percentile95, $0.maximum].map(format) }
            ?? Array(repeating: Format.unavailable, count: 5)
        return "| \(name) | \(values.joined(separator: " | ")) |"
    }

    private static func bytes(_ value: Double) -> String { Format.bytes(UInt64(max(value, 0))) }

    /// A process can be named anything, including text that would break the table.
    private static func escaped(_ name: String) -> String {
        String(name.map { $0.isNewline ? " " : $0 })
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "|", with: "\\|")
            .replacingOccurrences(of: "<", with: "&lt;")
    }
}

extension MonitorModel {
    /// Covers what is still in memory. Process names are included only when asked for.
    public func report(includingProcesses: Bool, isSampleData: Bool, date: Date = Date()) -> SessionReport {
        let points = history.system.elements
        var processes: [SessionReport.Process]?
        if includingProcesses {
            let all = (latest?.processes ?? []).compactMap { process -> SessionReport.Process? in
                let points = history.points(for: process.identity)
                guard let cpu = SessionReport.Statistics(points.compactMap(\.cpuUsage)) else { return nil }
                return SessionReport.Process(
                    pid: process.identity.pid, name: process.name, cpuUsage: cpu,
                    footprintBytes: SessionReport.Statistics(points.compactMap { $0.footprintBytes.map { Double($0) } })
                )
            }
            processes = Array(all.sorted { $0.cpuUsage.mean > $1.cpuUsage.mean }.prefix(10))
        }
        return SessionReport(
            created: date,
            isSampleData: isSampleData,
            host: host,
            intervalSeconds: interval / .seconds(1),
            cpuBusy: .init(points.compactMap(\.cpuBusy)),
            memoryUsedBytes: .init(points.compactMap { $0.memoryUsedBytes.map { Double($0) } }),
            swapUsedBytes: .init(points.compactMap { $0.swapUsedBytes.map { Double($0) } }),
            receivedBytesPerSecond: .init(points.compactMap(\.receivedBytesPerSecond)),
            sentBytesPerSecond: .init(points.compactMap(\.sentBytesPerSecond)),
            overheadFraction: .init(points.compactMap(\.overheadFraction)),
            processes: processes,
            readings: points.map {
                SessionReport.Reading(
                    date: $0.date, segment: $0.segment, cpuBusy: $0.cpuBusy, memoryUsedBytes: $0.memoryUsedBytes,
                    swapUsedBytes: $0.swapUsedBytes, pressure: $0.pressure,
                    receivedBytesPerSecond: $0.receivedBytesPerSecond, sentBytesPerSecond: $0.sentBytesPerSecond,
                    overheadFraction: $0.overheadFraction
                )
            }
        )
    }
}
