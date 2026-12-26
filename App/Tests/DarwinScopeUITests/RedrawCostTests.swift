import AppKit
import Darwin
import DarwinScopeTelemetry
import SwiftUI
import Testing
@testable import DarwinScopeAppCore
@testable import DarwinScopeUI

/// Prints what it costs to show one more snapshot in the whole window. Opt-in, because a timing
/// is not a pass or a fail. The value is how many snapshots the charts already hold:
///
///     DARWINSCOPE_BENCH=300 App/Scripts/swift.sh test -c release -Xswiftc -enable-testing --filter RedrawCost
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["DARWINSCOPE_BENCH"] != nil))
struct RedrawCostTests {
    @Test func window() async throws {
        let points = Int(ProcessInfo.processInfo.environment["DARWINSCOPE_BENCH"] ?? "") ?? 300
        let source = MockTelemetrySource()
        let model = MonitorModel(source: source)
        var generator = source.makeGenerator(interval: .seconds(1))
        var second = 0.0
        func advance() {
            model.receive(padded(generator.next(date: Date(timeIntervalSince1970: 1_800_000_000 + second))))
            second += 1
        }
        for _ in 0..<points { advance() }

        // Ordered in far outside the visible screens, because a window that is not ordered in
        // skips drawing. It never becomes active.
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: 1180, height: 780),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: RootView(exporter: ReportExporter(model: model, origin: .sample)))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        // At the real pace, so that anything still running between updates counts.
        for _ in 0..<2 { advance(); try await Task.sleep(for: .seconds(1)) }
        let updates = 12
        let start = used()
        for _ in 0..<updates { advance(); try await Task.sleep(for: .seconds(1)) }
        let end = used()
        let digits = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(1))
        let time = ((end.milliseconds - start.milliseconds) / Double(updates)).formatted(digits)
        let work = ((end.millionInstructions - start.millionInstructions) / Double(updates)).formatted(digits)
        print("REDRAW points=\(points) cpu_ms=\(time) million_instructions=\(work) per update")
    }

    /// Adds invented processes, because a Mac runs far more than the mock lists.
    private func padded(_ snapshot: TelemetrySnapshot) -> TelemetrySnapshot {
        var snapshot = snapshot
        let measured = snapshot.processes.filter { $0.metrics.value != nil }
        for index in 0..<700 {
            var copy = measured[index % measured.count]
            copy.identity.pid = Int32(10_000 + index)
            snapshot.processes.append(copy)
        }
        return snapshot
    }

    /// Totals for every thread of this process. Instructions are the steadier figure, because
    /// the same work takes more CPU time on slower cores.
    private func used() -> (milliseconds: Double, millionInstructions: Double) {
        var info = rusage_info_v6()
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func milliseconds(_ time: timeval) -> Double { Double(time.tv_sec) * 1000 + Double(time.tv_usec) / 1000 }
        return (milliseconds(usage.ru_utime) + milliseconds(usage.ru_stime), Double(info.ri_instructions) / 1e6)
    }
}
