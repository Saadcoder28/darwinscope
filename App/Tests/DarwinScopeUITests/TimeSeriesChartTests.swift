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

@Suite struct ValueScaleTests {
    @Test func positionsRunFromTheBottomToTheTop() {
        let scale = ValueScale(100...500)
        #expect([100, 200, 500].map(scale.position(of:)) == [0, 0.25, 1])
        #expect([0, 0.25, 0.5, 0.75, 1].map(scale.value(at:)) == [100, 200, 300, 400, 500])
        // Beyond the scale, not moved to its edge.
        #expect(scale.position(of: 900) == 2)
    }

    @Test func aScaleWithoutHeightStillHasPositions() {
        let scale = ValueScale(3...3)
        #expect(scale.position(of: 3) == 0)
        #expect(scale.value(at: 0) == 3)
    }
}

/// The labels around the plot are views, and VoiceOver should not stop at each of them.
@MainActor @Suite struct ChartAccessibilityTests {
    @Test func aChartIsOneElementWithASummary() {
        let points = [0.2, 0.6, 0.4].enumerated().map {
            TimePoint(id: $0.offset, x: Date(timeIntervalSince1970: Double($0.offset)), y: $0.element, segment: 0)
        }
        let host = NSHostingView(rootView: TimeSeriesChart(
            name: "CPU", points: points, yDomain: 0...1, format: { Format.percent($0, digits: 0) }
        ))
        host.frame = CGRect(x: 0, y: 0, width: 480, height: 200)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        let expected = ["CPU over time", "Latest 40%, lowest 20%, highest 60%"]
        #expect(waitUntil { exposedElements(in: host).map(\.name).filter { !$0.isEmpty } == expected })
    }
}

/// Prints how much memory live charts gather. Opt-in, because other tests in the same
/// process allocate too. The value is the number of updates:
///
///     DARWINSCOPE_GROWTH=2000 App/Scripts/swift.sh test -c release -Xswiftc -enable-testing --filter MemoryGrowth
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["DARWINSCOPE_GROWTH"] != nil))
struct MemoryGrowthTests {
    private let updates = max(Int(ProcessInfo.processInfo.environment["DARWINSCOPE_GROWTH"] ?? "") ?? 2000, 4)

    @Test func dashboard() {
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
        measure("dashboard", DashboardView(model: model), size: CGSize(width: 1010, height: 780)) { _ in advance() }
    }

    /// The scale of the network charts follows the traffic.
    @Test(arguments: [false, true]) func chart(scaleChanges: Bool) {
        let step = Step()
        measure(
            scaleChanges ? "changing-scale" : "fixed-scale", SteppedChart(step: step, scaleChanges: scaleChanges),
            size: CGSize(width: 480, height: 200)
        ) { step.value = $0 }
    }

    private func measure(_ name: String, _ view: some View, size: CGSize, update: (Int) -> Void) {
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        for count in 0...updates {
            autoreleasepool {
                update(count)
                RunLoop.main.run(until: Date().addingTimeInterval(0.004))
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
            if count % (updates / 4) == 0 {
                var statistics = malloc_statistics_t()
                malloc_zone_statistics(nil, &statistics)
                print("GROWTH \(name) updates=\(count) heap_kib=\(statistics.size_in_use / 1024)")
            }
        }
    }
}

@MainActor @Observable private final class Step { var value = 0 }

private struct SteppedChart: View {
    let step: Step
    let scaleChanges: Bool

    var body: some View {
        let first = step.value
        TimeSeriesChart(
            name: "Test",
            points: (first..<first + 100).map {
                TimePoint(id: $0, x: Date(timeIntervalSince1970: Double($0)), y: Double($0 % 7) / 10, segment: 0)
            },
            yDomain: 0...(scaleChanges && first.isMultiple(of: 2) ? 2 : 1),
            format: { Format.percent($0) }
        )
    }
}
