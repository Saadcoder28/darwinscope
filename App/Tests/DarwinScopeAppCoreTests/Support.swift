import DarwinScopeTelemetry
import Foundation
@testable import DarwinScopeAppCore

func snapshots(
    _ count: Int, scenario: MockTelemetrySource.Scenario = .steady, seed: UInt64 = 1
) -> [TelemetrySnapshot] {
    var generator = MockTelemetrySource(scenario: scenario, seed: seed).makeGenerator(interval: .seconds(1))
    return (0..<count).map { generator.next(date: Date(timeIntervalSince1970: Double($0))) }
}
