import DarwinScopeTelemetry
import Foundation
import Testing
@testable import DarwinScopeAppCore

@Suite struct FormatTests {
    @Test func unknownIsNeverZero() {
        #expect(Format.bytes(nil) == Format.unavailable)
        #expect(Format.percent(nil) == Format.unavailable)
        #expect(Format.percent(.nan) == Format.unavailable)
        #expect(Format.bytesPerSecond(-1) == Format.unavailable)
        #expect(Format.bytesPerSecond(.infinity) == Format.unavailable)
        #expect(Format.watts(nil) == Format.unavailable)
    }

    @Test func zeroIsWrittenAsANumber() {
        #expect(Format.bytes(0).contains("0"))
        #expect(Format.bytesPerSecond(0).contains("0"))
    }

    @Test func cpuTime() {
        #expect(Format.cpuTime(nanoseconds: 0) == "0:00.00")
        #expect(Format.cpuTime(nanoseconds: 61_230_000_000) == "1:01.23")
        #expect(Format.cpuTime(nanoseconds: 3_661_000_000_000) == "1:01:01.00")
    }

    @Test func largestValuesDoNotTrap() {
        _ = Format.bytes(.max)
        _ = Format.bytesPerSecond(.greatestFiniteMagnitude)
        _ = Format.cpuTime(nanoseconds: .max)
    }
}
