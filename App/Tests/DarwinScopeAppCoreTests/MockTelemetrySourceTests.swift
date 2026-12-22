import DarwinScopeTelemetry
import Foundation
import Testing
@testable import DarwinScopeAppCore

@Suite struct MockTests {
    @Test func sameSeedSameData() {
        #expect(snapshots(40, scenario: .cpuSpikes) == snapshots(40, scenario: .cpuSpikes))
        #expect(snapshots(5, seed: 1) != snapshots(5, seed: 2))
    }

    @Test(arguments: MockTelemetrySource.Scenario.allCases)
    func respectsTheInterfaceContract(scenario: MockTelemetrySource.Scenario) {
        let all = snapshots(120, scenario: scenario)
        #expect(all[0].cpu == nil && all[0].intervalNanoseconds == nil && all[0].started.isEmpty)
        for snapshot in all.dropFirst() {
            for load in (snapshot.cpu?.cores.map(\.load) ?? []) {
                #expect(abs(load.busy + load.idle - 1) < 1e-9)
                #expect((0...1).contains(load.busy))
            }
            #expect(Set(snapshot.processes.map(\.id)).count == snapshot.processes.count)
        }
    }
}
