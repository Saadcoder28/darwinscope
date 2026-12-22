import DarwinScopeTelemetry
import Foundation
import Testing
@testable import DarwinScopeAppCore

@MainActor @Suite struct SessionReportTests {
    private func model(_ snapshots: [TelemetrySnapshot]) -> MonitorModel {
        let model = MonitorModel(source: MockTelemetrySource())
        for snapshot in snapshots { model.receive(snapshot) }
        return model
    }

    @Test func statisticsUseActualReadings() throws {
        let statistics = try #require(SessionReport.Statistics((1...20).map(Double.init).shuffled() + [.nan]))
        #expect(statistics.count == 20)
        #expect(statistics.minimum == 1)
        #expect(statistics.median == 10)
        #expect(statistics.mean == 10.5)
        #expect(statistics.percentile95 == 19)
        #expect(statistics.maximum == 20)
        #expect(SessionReport.Statistics([]) == nil)
        #expect(SessionReport.Statistics([3])?.percentile95 == 3)
    }

    @Test func leavesProcessNamesOutUnlessAsked() throws {
        let model = model(snapshots(30))
        let names = Set(snapshots(30).flatMap(\.processes).map(\.name))
        let without = model.report(includingProcesses: false, isSampleData: true)
        let text = without.markdown() + String(decoding: try without.json(), as: UTF8.self)
        #expect(names.allSatisfy { !text.contains($0) })

        let with = model.report(includingProcesses: true, isSampleData: true)
        #expect(with.processes?.first?.name == "swift-frontend")
        #expect(with.markdown().contains("swift-frontend"))
    }

    @Test func jsonRoundTrips() throws {
        var all = snapshots(5)
        all[3].cpu = nil
        let date = Date(timeIntervalSince1970: 100)
        let report = model(all).report(includingProcesses: true, isSampleData: false, date: date)
        #expect(report.cpuBusy?.count == all.compactMap(\.cpu).count)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(SessionReport.self, from: report.json()) == report)
    }

    @Test func anEmptySessionHasNoInventedNumbers() {
        let report = model([]).report(includingProcesses: true, isSampleData: false)
        #expect(report.cpuBusy == nil)
        #expect(report.markdown().contains("Readings: none"))
        #expect(report.markdown().contains("| Swap used | — | — | — | — | — |"))
    }

    @Test func namesCannotBreakTheTable() {
        var all = snapshots(3)
        for index in all.indices {
            all[index].processes = all[index].processes.filter { $0.metrics.value != nil }.prefix(1).map {
                var process = $0
                process.name = "a|b\nc"
                return process
            }
        }
        let text = model(all).report(includingProcesses: true, isSampleData: true).markdown()
        #expect(text.contains("| a\\|b c |"))
        #expect(text.contains("invented"))
    }
}
