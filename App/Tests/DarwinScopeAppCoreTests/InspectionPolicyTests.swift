import DarwinScopeTelemetry
import Foundation
import Testing
@testable import DarwinScopeAppCore

@Suite struct InspectionPolicyTests {
    private func process(_ path: String?) -> ProcessSample {
        ProcessSample(
            identity: ProcessIdentity(pid: 1, startTimeMicroseconds: 1), parentPID: 0, userID: 501,
            name: "test", executablePath: path, metrics: .restricted
        )
    }

    private let policy = InspectionPolicy.executables(inside: [URL(filePath: "/work/tests", directoryHint: .isDirectory)])

    @Test(arguments: ["/work/tests/spin", "/work/tests/nested/spin", "/work/other/../tests/spin"])
    func allowsWorkloads(path: String) {
        #expect(policy.allows(process(path)))
    }

    @Test(arguments: [
        "/Applications/Safari.app/Contents/MacOS/Safari", "/work/tests-other/spin", "/work/tests",
        "/work/tests/../private/tool", "work/tests/spin", "", nil,
    ])
    func refusesEverythingElse(path: String?) {
        #expect(!policy.allows(process(path)))
    }

    @Test func rootFolderDoesNotUnlockEverything() {
        let root = InspectionPolicy.executables(inside: [URL(filePath: "/", directoryHint: .isDirectory)])
        #expect(!root.allows(process("/usr/bin/yes")))
        #expect(!InspectionPolicy.nothing.allows(process("/usr/bin/yes")))
    }
}

@Suite struct AxisScaleTests {
    @Test func coversTheValue() {
        #expect(AxisScale.bytes(upTo: 0).upperBound == 1_048_576)
        #expect(AxisScale.bytes(upTo: 940 * 1_048_576).upperBound == 1_073_741_824)
        #expect(AxisScale.bytes(upTo: .greatestFiniteMagnitude).upperBound.isFinite)
        #expect(AxisScale.overhead(upTo: 0.0021) == 0...0.004)
        #expect(AxisScale.overhead(upTo: 0.005) == 0...0.008)
        #expect(AxisScale.cores(upTo: 0.2) == 0...1)
        #expect(AxisScale.cores(upTo: 3.1) == 0...4)
        #expect(AxisScale.cores(upTo: 4.6) == 0...8)
        #expect(AxisScale.cores(upTo: .nan) == 0...1)
        #expect(AxisScale.cores(upTo: .infinity).upperBound.isFinite)
    }
}
