import Testing
@testable import ExperimentSupport

struct QuietCheckTests {
    @Test func needsSixQuietReadingsInARow() {
        #expect(!QuietCheck.isQuiet(Array(repeating: 0.01, count: 5)))
        #expect(QuietCheck.isQuiet(Array(repeating: 0.049, count: 6)))
        #expect(!QuietCheck.isQuiet([0.01, 0.01, 0.01, 0.05, 0.01, 0.01, 0.01]))
        #expect(QuietCheck.isQuiet([0.9] + Array(repeating: 0.01, count: 6)))
    }

    @Test func systemLoadIsAShare() {
        var load = SystemLoad()
        var value = 0
        for i in 0..<30_000_000 { value &+= i }
        #expect(value != 1)
        #expect((0...1).contains(load.next()))
    }
}

struct DisturbanceTests {
    private let second: UInt64 = 1_000_000_000

    /// A reading every quarter of a second, from a target that got the given share in each second.
    private func points(_ shares: [Double]) -> [Disturbance.Point] {
        var points = [Disturbance.Point(uptimeNanoseconds: 5 * second, cpuNanoseconds: 0)]
        for share in shares {
            for _ in 0..<4 {
                points.append(.init(
                    uptimeNanoseconds: points.last!.uptimeNanoseconds + second / 4,
                    cpuNanoseconds: points.last!.cpuNanoseconds + UInt64(share * 0.25e9)
                ))
            }
        }
        return points
    }

    @Test func findsTheShareOfEachSecond() {
        let shares = Disturbance.shares(points([0.1, 1, 0.5, 0.95]), from: 6 * second, seconds: 3)
        #expect(zip(shares, [1, 0.5, 0.95]).allSatisfy { abs($0 - $1) < 1e-6 })
        // Between two readings.
        let half = Disturbance.shares(points([0, 1]), from: 5 * second + second / 2, seconds: 1)
        #expect(abs(half[0] - 0.5) < 1e-6)
        #expect(Disturbance.shares([], from: 0, seconds: 1).isEmpty)
    }

    @Test func toleratesTwoSlowSeconds() {
        let fine = Array(repeating: 0.98, count: 118)
        #expect(!Disturbance.isDisturbed(shares: fine + [0.2, 0.89], thermallyNominal: true))
        #expect(Disturbance.isDisturbed(shares: fine + [0.89, 0.89, 0.89], thermallyNominal: true))
        #expect(!Disturbance.isDisturbed(shares: fine + [0.9, 0.9, 0.9], thermallyNominal: true))
        #expect(Disturbance.isDisturbed(shares: fine, thermallyNominal: false))
    }
}
