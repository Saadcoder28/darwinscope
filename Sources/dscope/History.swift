import DarwinScopeStore
import Foundation

/// Prints recorded totals, about 30 lines at most, and the processes that used the most CPU time.
@MainActor func printHistory(path: String, minutes: Int, top: Int) async throws {
    // Opening a missing file would create it.
    guard FileManager.default.fileExists(atPath: path) else { throw CocoaError(.fileNoSuchFile) }
    let store = try TelemetryStore(url: URL(filePath: path))
    let end = Date()
    let range = end.addingTimeInterval(-60 * Double(minutes))..<end
    // The finest resolution that is kept for that long.
    let resolution: HistoryResolution = minutes <= 60 ? .second : minutes <= 1440 ? .tenSeconds : .minute

    let step = max(60, (Double(minutes) * 2 / 60).rounded(.up) * 60)
    func rows(_ metric: SystemMetric) async throws -> [Date: Rollup] {
        var rows: [Date: Rollup] = [:]
        for point in try await store.history(of: metric, in: range, resolution: resolution) {
            let time = Date(timeIntervalSince1970: (point.start.timeIntervalSince1970 / step).rounded(.down) * step)
            rows[time] = rows[time].map { $0.combined(with: point.value) } ?? point.value
        }
        return rows
    }
    let cpu = try await rows(.cpuBusy), memory = try await rows(.memoryUsedBytes), swap = try await rows(.swapUsedBytes)
    let times = Set(cpu.keys).union(memory.keys).sorted()
    guard !times.isEmpty else { return print("nothing recorded in the last \(minutes) minutes") }

    print("from              CPU mean    peak   memory used        swap")
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    func pad(_ text: String?, _ width: Int) -> String {
        let text = text ?? "-"
        return String(repeating: " ", count: max(0, width - text.count)) + text
    }
    for time in times {
        print(formatter.string(from: time)
            + pad(cpu[time].map { percent($0.mean) }, 10) + pad(cpu[time].map { percent($0.maximum) }, 8)
            + pad(memory[time].map { megabytes(UInt64($0.mean)) }, 14) + pad(swap[time].map { megabytes(UInt64($0.mean)) }, 12))
    }

    let processes = try await store.busiestProcesses(in: range, resolution: resolution, limit: top)
    guard !processes.isEmpty else { return }
    print("\nCPU time, counted only while a process was among the largest:")
    for process in processes {
        print("  \(process.identity.pid)\t\(String(format: "%.1f s", process.cpuSeconds))\t\(process.name)")
    }
}
