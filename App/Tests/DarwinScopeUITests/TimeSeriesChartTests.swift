import AppKit
import Darwin
import DarwinScopeTelemetry
import SwiftUI
import Testing
@testable import DarwinScopeAppCore
@testable import DarwinScopeUI

@Suite struct TimeAxisTests {
    private func points(_ seconds: [Double]) -> [TimePoint] {
        seconds.enumerated().map {
            TimePoint(id: $0.offset, x: Date(timeIntervalSince1970: 1_800_000_000 + $0.element), y: 0, segment: 0)
        }
    }

    @Test func positionsRunFromTheFirstPointToTheLast() {
        let points = points([0, 1.5, 6])
        let axis = TimeAxis(points)
        #expect(points.map { axis.position(of: $0.x) } == [0, 0.25, 1])
        #expect([0, 0.25, 1].map(axis.date(at:)) == points.map(\.x))
        #expect(!axis.isInstant)
    }

    @Test(arguments: [[], [3], [3, 3]]) func oneMomentHasAPositionToo(seconds: [Double]) {
        let points = points(seconds)
        let axis = TimeAxis(points)
        #expect(axis.isInstant)
        #expect(points.allSatisfy { axis.position(of: $0.x) == 0 && axis.date(at: 0) == $0.x })
    }
}

/// Prints how much memory a live dashboard gathers. Opt-in, because other tests in the same
/// process allocate too. The value is the number of updates:
///
///     DARWINSCOPE_GROWTH=2000 App/Scripts/swift.sh test -c release -Xswiftc -enable-testing --filter MemoryGrowth
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["DARWINSCOPE_GROWTH"] != nil))
struct MemoryGrowthTests {
    @Test func dashboard() throws {
        let updates = max(Int(ProcessInfo.processInfo.environment["DARWINSCOPE_GROWTH"] ?? "") ?? 2000, 4)
        let source = MockTelemetrySource()
        // Full from the start, so that only what has no limit grows.
        let model = MonitorModel(source: source, history: TelemetryHistory(systemCapacity: 400, processCapacity: 50))
        var generator = source.makeGenerator(interval: .seconds(1))
        var second = 0.0
        func advance() {
            model.receive(generator.next(date: Date(timeIntervalSince1970: 1_800_000_000 + second)))
            second += 1
        }
        for _ in 0..<450 { advance() }
        let host = NSHostingView(rootView: DashboardView(model: model))
        host.frame = CGRect(x: 0, y: 0, width: 1010, height: 780)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        for update in 0...updates {
            autoreleasepool {
                advance()
                RunLoop.main.run(until: Date().addingTimeInterval(0.002))
                host.layoutSubtreeIfNeeded()
            }
            if update % (updates / 4) == 0 {
                var statistics = malloc_statistics_t()
                malloc_zone_statistics(nil, &statistics)
                print("GROWTH updates=\(update) heap_kib=\(statistics.size_in_use / 1024)")
            }
        }
    }
}
