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

    @Test func findsNothingWithoutADetector() {
        let model = MonitorModel(source: MockTelemetrySource())
        for snapshot in snapshots(60, scenario: .memoryPressure) { model.receive(snapshot) }
        #expect(!model.hasDiagnostics)
        #expect(model.findings.isEmpty)
    }

    private func finding(_ id: String, end: Date? = nil) -> Finding {
        Finding(id: id, kind: .highProcessCPU, severity: .notice, start: .distantPast, end: end, evidence: [])
    }

    @Test func heldFindingsKeepTheirPlaces() {
        let held = HeldFindings([finding("a"), finding("b"), finding("old", end: .now)])
        // "new" appears at the top, "a" ends, and "old" drops off the end of the list.
        let rows = held.rows(latest: [finding("new"), finding("b"), finding("a", end: .now)])
        #expect(rows.ongoing.map(\.id) == ["a", "b"])
        #expect(rows.ended.map(\.id) == ["old"])
        #expect(rows.ongoing.first?.isOngoing == false)
        #expect(rows.newCount == 1)
    }

    private func lines(_ metric: Finding.Evidence.Metric, _ observed: Double, peak: Double, limit: Double, ended: Bool) -> String {
        Finding(
            id: "a", kind: .highProcessCPU, severity: .notice, start: .distantPast, end: ended ? .distantFuture : nil,
            evidence: [.init(metric: metric, observed: observed, peak: peak, threshold: limit, seconds: 90)]
        ).evidenceLines.joined()
    }

    @Test func evidenceNeverClaimsTheLatestValueIsOverTheLimit() {
        let percent = { Format.percent($0, digits: 0) }
        #expect(lines(.processCPU, 0.8, peak: 1.6, limit: 0.9, ended: false)
            .contains("now \(percent(0.8)), highest \(percent(1.6)), limit \(percent(0.9))"))
        #expect(lines(.processCPU, 0.2, peak: 1.6, limit: 0.9, ended: true).contains("last \(percent(0.2))"))
    }

    @Test func pressureIsShownInWords() {
        #expect(lines(.memoryPressureLevel, 1, peak: 2, limit: 1, ended: false)
            .hasPrefix("Memory pressure: warning, highest critical"))
    }
}
