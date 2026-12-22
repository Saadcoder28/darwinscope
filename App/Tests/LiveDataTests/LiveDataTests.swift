import DarwinScopeAppCore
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
}
