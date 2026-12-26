import DarwinScopeTelemetry
import Foundation
import Testing
@testable import DarwinScopeAppCore

@MainActor @Suite struct NetworkTests {
    private func model(_ count: Int, network: Bool = true) -> MonitorModel {
        let source = MockTelemetrySource()
        let model = MonitorModel(source: source)
        var generator = source.makeGenerator(interval: .seconds(1))
        for second in 0..<count {
            var snapshot = generator.next(date: Date(timeIntervalSince1970: 1_800_000_000 + Double(second)))
            if !network { snapshot.network = nil }
            model.receive(snapshot)
        }
        return model
    }

    @Test func historyKeepsTrafficOfAdaptersOnly() throws {
        let model = model(3)
        let points = model.history.system.elements
        #expect(points[0].receivedBytesPerSecond == nil && points[0].sentBytesPerSecond == nil)
        let en0 = try #require(model.latest?.network?.interfaces.first { $0.name == "en0" })
        #expect(points[2].receivedBytesPerSecond == en0.received.bytesPerSecond)
        #expect(points[2].sentBytesPerSecond == en0.sent.bytesPerSecond)
    }

    @Test func reportCoversTraffic() throws {
        let report = model(10).report(includingProcesses: false, isSampleData: true)
        #expect(report.receivedBytesPerSecond?.count == 9)
        #expect(report.sentBytesPerSecond?.count == 9)
        #expect(report.readings[0].receivedBytesPerSecond == nil && report.readings[1].receivedBytesPerSecond != nil)
        #expect(report.markdown().contains("| Network received |"))
    }

    @Test func missingTrafficStaysMissing() throws {
        let report = model(3, network: false).report(includingProcesses: false, isSampleData: true)
        #expect(report.receivedBytesPerSecond == nil)
        #expect(report.markdown().contains("| Network sent | — | — | — | — | — |"))
        #expect(!String(decoding: try report.json(), as: UTF8.self).contains("BytesPerSecond"))
    }

    @Test func scaleHasRoundQuarters() {
        let tops = [0, 1000, 1001, 3000, 8001, 1_500_000, 95_000_000].map { AxisScale.traffic(upTo: $0).upperBound }
        #expect(tops == [1000, 1000, 2000, 4000, 10_000, 2_000_000, 100_000_000])
        #expect(AxisScale.traffic(upTo: .infinity).upperBound.isFinite)
    }
}
