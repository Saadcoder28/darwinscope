import Darwin
import DarwinScopeDiagnostics
import DarwinScopeTelemetry
import Testing
@testable import DarwinScopeEngine

extension LiveTargetTests {
    @Suite struct DiagnosisTests {
        /// The detector on real snapshots, with limits low enough for a short test on a busy machine.
        @Test(.timeLimit(.minutes(1))) func findsABusyProcessUntilItEnds() async throws {
            var rules = DetectionRules()
            rules.processCPU = .init(threshold: 0.2, noticeAfter: 1, warningAfter: nil)
            rules.smoothing = 0.5
            rules.endsAfter = 1
            var detector = BottleneckDetector(rules: rules)
            let target = try StackTarget(launching: .syntheticWorkload, in: products)
            let configuration = SamplingConfiguration(interval: .milliseconds(200), bufferCapacity: 100)
            var wasFound = false
            for await snapshot in LiveTelemetrySource().snapshots(configuration: configuration) {
                let finding = detector.add(snapshot).first { $0.process?.pid == target.pid }
                guard let finding else { continue }
                #expect(finding.kind == .highProcessCPU && finding.processName == "SyntheticWorkload")
                if finding.end != nil { break }
                if !wasFound { kill(target.pid, SIGKILL) }
                wasFound = true
            }
            #expect(wasFound)
        }
    }
}
