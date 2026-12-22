import DarwinScopeTelemetry
import Foundation
import Testing
@testable import DarwinScopeAppCore

@MainActor @Suite struct FindingTests {
    @Test func ongoingFindingsComeFirstAndMostSevereFirst() throws {
        let model = MonitorModel(source: MockTelemetrySource(), detector: SampleFindingDetector())
        for snapshot in snapshots(200, scenario: .memoryPressure) { model.receive(snapshot) }
        let findings = model.findings
        #expect(findings.first?.kind == .memoryPressure)
        let firstEnded = findings.firstIndex { !$0.isOngoing } ?? findings.endIndex
        #expect(findings[firstEnded...].allSatisfy { !$0.isOngoing })
        #expect(Set(findings.map(\.id)).count == findings.count)
    }

    @Test func anEpisodeKeepsItsIdentityUntilItEnds() {
        var detector = SampleFindingDetector()
        let results = snapshots(40, scenario: .cpuSpikes).map { detector.add($0).filter { $0.kind == .cpuSaturation } }
        let ongoing = Set(results.flatMap(\.self).filter(\.isOngoing).map(\.id))
        #expect(ongoing.count == 1)
        #expect(results.last?.first?.end != nil)
        #expect(results.last?.first?.id == ongoing.first)
    }

    @Test func remembersTheNameOfAProcessOnlyWhileAFindingNeedsIt() {
        let model = MonitorModel(source: MockTelemetrySource(), detector: SampleFindingDetector())
        for snapshot in snapshots(60) { model.receive(snapshot) }
        let needed = Set(model.findings.compactMap(\.process))
        #expect(!needed.isEmpty)
        #expect(Set(model.findingProcessNames.keys) == needed)
        #expect(model.findingProcessNames.values.allSatisfy { $0 == "swift-frontend" })
    }

    @Test func findsNothingWithoutADetector() {
        let model = MonitorModel(source: MockTelemetrySource())
        for snapshot in snapshots(60, scenario: .memoryPressure) { model.receive(snapshot) }
        #expect(!model.hasDiagnostics)
        #expect(model.findings.isEmpty)
    }

    @Test func evidenceStatesTheLimit() {
        let evidence = Finding.Evidence(observed: 1.6, threshold: 1, unit: .fraction, seconds: 90)
        #expect(evidence.summary.contains(Format.percent(1.6, digits: 0)))
        #expect(evidence.summary.contains(Format.percent(1, digits: 0)))
    }
}
