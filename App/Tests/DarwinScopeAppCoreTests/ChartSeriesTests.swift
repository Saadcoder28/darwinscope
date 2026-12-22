import DarwinScopeTelemetry
import Foundation
import Testing
@testable import DarwinScopeAppCore

@Suite struct ChartSeriesTests {
    private func points(_ seconds: [Double]) -> [TimePoint] {
        seconds.enumerated().map {
            TimePoint(id: $0, x: Date(timeIntervalSince1970: $1), y: 0, segment: 0)
        }
    }

    @Test func missingValuesBreakTheLine() {
        var history = TelemetryHistory()
        for (index, var snapshot) in snapshots(6).enumerated() {
            if index == 3 { snapshot.cpu = nil }
            history.append(snapshot)
        }
        let series = [TimePoint](history.system.elements) { $0.cpuBusy }
        // The first snapshot never has a load, and the fourth lost its reading.
        #expect(series.map(\.id) == [1, 2, 4, 5])
        #expect(series.map(\.segment) == [0, 0, 1, 1])
    }

    @Test func byteCountsKeepTheirMagnitude() {
        var history = TelemetryHistory()
        let snapshot = snapshots(1)[0]
        history.append(snapshot)
        let series = [TimePoint](history.system.elements, bytes: { $0.memoryUsedBytes })
        #expect(series.first?.y == Double(snapshot.memory!.usedBytes))
    }

    @Test func findsTheNearestPoint() {
        let series = points([10, 20, 40])
        func nearest(_ second: Double) -> Int? {
            series.nearest(to: Date(timeIntervalSince1970: second))?.id
        }
        #expect(nearest(0) == 0)
        #expect(nearest(14) == 0)
        #expect(nearest(16) == 1)
        #expect(nearest(31) == 2)
        #expect(nearest(99) == 2)
        #expect(points([]).nearest(to: .now) == nil)
    }
}
