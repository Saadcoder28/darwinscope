import Foundation
import Testing
@testable import ExperimentSupport

@Suite struct MachineStateTests {
    @Test func readsMemoryPressureAndSwap() throws {
        #expect([1, 2, 4].contains(try #require(MachineState.memoryPressureLevel)))
        #expect(MachineState.swapUsedBytes != nil)
    }

    /// The tuning runs were recorded without memory pressure and swap.
    @Test func readsOlderReadings() throws {
        let old = #"{"uptimeNanoseconds":1,"systemLoad":0.5,"isThermallyNominal":true,"footprintBytes":2}"#
        let reading = try JSONDecoder().decode(Monitor.Reading.self, from: Data(old.utf8))
        #expect(reading.memoryPressureLevel == nil && reading.swapUsedBytes == nil && reading.footprintBytes == 2)
    }
}
