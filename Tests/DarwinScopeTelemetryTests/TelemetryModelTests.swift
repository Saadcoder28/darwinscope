import DarwinScopeTelemetry
import Foundation
import Testing

@Suite struct TelemetryModelTests {
    @Test func reusedPIDIsADifferentProcess() {
        let first = ProcessIdentity(pid: 42, startTimeMicroseconds: 1)
        let second = ProcessIdentity(pid: 42, startTimeMicroseconds: 2)
        #expect(Set([first, second]).count == 2)
    }

    @Test func configurationClampsOutOfRangeValues() {
        let low = SamplingConfiguration(interval: .zero, bufferCapacity: -3)
        #expect(low.interval == .milliseconds(10))
        #expect(low.bufferCapacity == 1)
        #expect(SamplingConfiguration(interval: .seconds(3600)).interval == .seconds(60))
    }

    @Test func decodingCannotBypassClamping() throws {
        struct Raw: Encodable { var interval: Duration; var bufferCapacity: Int }
        let data = try JSONEncoder().encode(Raw(interval: .zero, bufferCapacity: 0))
        let decoded = try JSONDecoder().decode(SamplingConfiguration.self, from: data)
        #expect(decoded == SamplingConfiguration(interval: .milliseconds(10), bufferCapacity: 1))
    }

    @Test func appMemoryDoesNotUnderflow() {
        // The kernel's counters are not read atomically, so purgeable can exceed anonymous.
        let sample = MemorySample(
            physicalBytes: 100, freeBytes: 0, activeBytes: 0, inactiveBytes: 0, wiredBytes: 7,
            compressorBytes: 3, anonymousBytes: 10, purgeableBytes: 20, fileBackedBytes: 0,
            swapUsedBytes: 0, swapTotalBytes: 0, pressure: nil
        )
        #expect(sample.appBytes == 0)
        #expect(sample.usedBytes == 10)
    }

    @Test func onlyAvailableMetricsHaveAValue() {
        #expect(ProcessMetricsResult.restricted.value == nil)
        #expect(ProcessMetricsResult.exited.value == nil)
        #expect(ProcessMetricsResult.failed(errno: 5).value == nil)
    }
}
