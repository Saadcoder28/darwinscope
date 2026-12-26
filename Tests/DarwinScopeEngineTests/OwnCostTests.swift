import DarwinScopeEngine
import Foundation
import Testing
@testable import ExperimentSupport

@Suite struct OwnCostPlanTests {
    @Test func everyRoundHasEveryConditionInAnotherOrder() {
        let plan = OwnCost.plan(rounds: 3, app: true), count = OwnCost.Condition.allCases.count
        #expect(plan.count == 3 * count && Set(plan.map(\.id)).count == plan.count)
        let rounds = (0..<3).map { round in plan[(round * count)..<((round + 1) * count)].map(\.condition) }
        #expect(rounds.allSatisfy { Set($0) == Set(OwnCost.Condition.allCases) })
        #expect(Set(rounds.map(\.first)).count == 3)
        #expect(OwnCost.plan(rounds: 1, app: false).allSatisfy { !$0.condition.isApp })
    }

    @Test func costIsTheChangeOverTheMeasuredPart() {
        // The CPU time and energy before the first reading do not count.
        let record = OwnCost.Record(condition: .dscope1s, startedAt: Date(), quietReadings: [], readings: [
            .init(uptimeNanoseconds: 10_000_000_000, cpuNanoseconds: 5_000_000_000, energyNanojoules: 100, footprintBytes: 10),
            .init(uptimeNanoseconds: 11_000_000_000, cpuNanoseconds: 5_010_000_000, energyNanojoules: 100, footprintBytes: 30),
            .init(uptimeNanoseconds: 14_000_000_000, cpuNanoseconds: 5_040_000_000, energyNanojoules: 8_000_000_100, footprintBytes: 20),
        ])
        #expect(abs(record.cpuShare - 0.01) < 1e-9)
        #expect(abs(record.watts - 2) < 1e-9)
        #expect(record.medianFootprintBytes == 20)
    }

    @Test func growthIgnoresTheStartAndSmallChanges() throws {
        let mb = 1_048_576.0
        func growth(_ value: (Double) -> Double) throws -> OwnCost.Growth { try #require(OwnCost.Growth((0..<400).map { value(Double($0)) }, settling: 100)) }
        // Fills up at first, then stays.
        #expect(try !growth { min(20 + $0, 100) * mb }.isGrowing)
        #expect(try !growth { (100 + sin($0)) * mb }.isGrowing)
        #expect(try growth { (100 + $0 / 50) * mb }.isGrowing)
        // More than 2%, but less than 1 MiB.
        #expect(try !growth { (5 + $0 / 1000) * mb }.isGrowing)
        #expect(OwnCost.Growth([1, 2, 3], settling: 1) == nil)
    }
}

extension LiveTargetTests {
    @Suite struct OwnCostTests {
        @Test func measuresDscopeAndCleansUp() throws {
            var readings: [OwnCost.Reading] = []
            var subject: OwnCost.Subject? = try OwnCost.Subject(.dscopeSaving, programs: products, app: nil)
            usleep(500_000)
            try OwnCost.watch([try #require(subject)], seconds: 2, every: 1) { readings.append($1) }
            #expect(readings.count == 3)
            let first = try #require(readings.first), last = try #require(readings.last)
            #expect(last.uptimeNanoseconds - first.uptimeNanoseconds >= 1_900_000_000)
            #expect(last.cpuNanoseconds > first.cpuNanoseconds)
            #expect(last.footprintBytes > 0 && last.threads > 0 && last.descriptors >= 3)
            subject = nil
            let left = try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path(percentEncoded: false))
            #expect(!left.contains { $0.hasPrefix("OwnCost-") })
        }

        @Test func reportsAProgramThatEnds() throws {
            let empty = FileManager.default.temporaryDirectory.appending(path: "nothing-\(UUID().uuidString)")
            #expect(throws: (any Error).self) { try OwnCost.Subject(.dscope1s, programs: empty, app: nil) }
            #expect(throws: OwnCostError.self) { try OwnCost.Subject(.appVisible, programs: products, app: nil) }
        }
    }
}
