import DarwinScopeTelemetry
import Foundation
import Testing
@testable import DarwinScopeAppCore

@Suite struct DownsamplingTests {
    private func series(_ values: [Double], segment: (Int) -> Int = { _ in 0 }) -> [ChartPoint<Int>] {
        values.enumerated().map { ChartPoint(id: $0, x: $0, y: $1, segment: segment($0)) }
    }

    @Test func keepsASinglePointSpike() {
        var values = [Double](repeating: 1, count: 10_000)
        values[4321] = 99
        let result = Downsampling.minMax(series(values), limit: 200)
        #expect(result.count <= 200)
        #expect(result.contains { $0.x == 4321 && $0.y == 99 })
        #expect(result.map(\.x) == result.map(\.x).sorted())
    }

    @Test func leavesShortSeriesAlone() {
        let points = series([1, 2, 3])
        #expect(Downsampling.minMax(points, limit: 10) == points)
    }

    @Test func keepsEverySegment() {
        let points = series((0..<1000).map(Double.init)) { $0 / 100 }
        let result = Downsampling.minMax(points, limit: 50)
        #expect(Set(result.map(\.segment)) == Set(0..<10))
    }
}
