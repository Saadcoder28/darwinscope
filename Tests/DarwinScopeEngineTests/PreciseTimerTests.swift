import Testing
@testable import DarwinScopeEngine

@Suite struct PreciseTimerTests {
    /// Ordinary waits this long end 2 to 10 ms late on a Mac whose display is off.
    @Test func endsWaitsOnTime() {
        let timer = PreciseTimer()
        let late = (0..<20).map { _ in
            let end = Clock.uptimeNanoseconds() + 20_000_000
            timer.wait(until: end)
            return Int64(Clock.uptimeNanoseconds()) - Int64(end)
        }.sorted()
        #expect(late[0] >= -1_000)
        // Not all of them: other tests keep the machine busy.
        #expect(late[5] < 1_000_000)
    }

    @Test func returnsAtOnceWhenTheTimeHasPassed() {
        let timer = PreciseTimer(), start = Clock.uptimeNanoseconds()
        timer.wait(until: 0)
        timer.wait(until: start)
        #expect(Clock.uptimeNanoseconds() - start < 50_000_000)
    }
}
