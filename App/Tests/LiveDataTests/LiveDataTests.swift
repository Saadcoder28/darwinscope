import DarwinScopeAppCore
import DarwinScopeDiagnostics
import DarwinScopeEngine
import DarwinScopeTelemetry
import Foundation
import Testing

/// Runs the app's model on the real engine. Expectations compare plain values worked out
/// beforehand, so that a failure never prints the names of processes on this Mac.
@MainActor @Suite struct LiveDataTests {
    @Test func modelRecordsThisMac() async throws {
        let model = MonitorModel(source: LiveTelemetrySource(), interval: .milliseconds(300))
        model.start()
        let deadline = ContinuousClock.now + .seconds(10)
        while model.history.system.count < 4 {
            try #require(ContinuousClock.now < deadline, "Timed out")
            try await Task.sleep(for: .milliseconds(20))
        }
        model.pause()

        let points = model.history.system.elements
        let firstHasLoad = points[0].cpuBusy != nil
        #expect(!firstHasLoad, "A load needs two readings")
        let loads = points.dropFirst().compactMap(\.cpuBusy)
        #expect(loads.count == points.count - 1)
        #expect(loads.allSatisfy { (0...1).contains($0) })
        let memory = try #require(points.last?.memoryUsedBytes)
        #expect(memory > 0 && memory <= model.host.physicalMemoryBytes)
        let network = points.map(\.receivedBytesPerSecond)
        let firstHasTraffic = network[0] != nil
        #expect(!firstHasTraffic, "A rate needs two readings")
        #expect(network.dropFirst().allSatisfy { ($0 ?? -1) >= 0 })
        let segments = Set(points.map(\.segment)).count
        #expect(segments == 1)

        let pid = ProcessInfo.processInfo.processIdentifier
        let own = model.latest?.processes.first { $0.identity.pid == pid }
        let footprint = own?.metrics.value?.physicalFootprintBytes ?? 0
        #expect(footprint > 0, "The test process should be listed with its memory")

        // The default policy refuses even a process the kernel would let us read.
        if let own {
            let allowed = model.canInspect(own)
            #expect(!allowed)
            await #expect(throws: InspectionNotAllowed.self) { try await model.inspect(own) }
        }
    }

    /// The engine's own rules, on invented snapshots.
    @Test func modelShowsWhatTheDetectorFinds() async throws {
        let source = MockTelemetrySource(scenario: .memoryPressure)
        var rules = DetectionRules()
        rules.memoryPressureAfter = 0
        let model = MonitorModel(
            source: source, interval: .milliseconds(10), detector: BottleneckDetector(rules: rules)
        )
        model.start()
        let deadline = ContinuousClock.now + .seconds(10)
        while !model.findings.contains(where: { $0.kind == .memoryPressure }) {
            try #require(ContinuousClock.now < deadline, "Timed out")
            try await Task.sleep(for: .milliseconds(10))
        }
        model.pause()
        let finding = try #require(model.findings.first)
        #expect(finding.isOngoing)
        #expect(finding.evidenceLines.count == finding.evidence.count)
    }

    /// Starts each test program that the app offers, from where the app would find it.
    @Test func profilesTheTestPrograms() async throws {
        let folder = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent()
        for target in ProfileTarget.testPrograms(in: folder) {
            let model = ProfileModel(source: LiveProfileSource(), targets: [target])
            model.seconds = 2.5
            model.start()
            let deadline = ContinuousClock.now + .seconds(20)
            while model.status == .running {
                try #require(ContinuousClock.now < deadline, "Timed out")
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(model.status == .finished(.timeUp), "\(target.title)")
            let report = try #require(model.report)
            #expect(report.sampleCount > 0 && report.profilerShare > 0)
            #expect(model.rates.count >= 2 && model.rates.allSatisfy { $0.y >= 0 })
            if target.title == "Steady split" {
                func share(_ name: String) -> Double { report.functions.first { $0.name == name }?.share ?? 0 }
                #expect(abs(share("work_a") / (share("work_a") + share("work_b")) - 0.75) < 0.15)
            }
        }
    }
}

private final class Marker {}
