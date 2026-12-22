import Darwin
import DarwinScopeTelemetry
import Foundation
import Testing
@testable import DarwinScopeEngine

private func counters(at uptime: UInt64, cpu: UInt64 = 0, read: UInt64 = 0, energy: UInt64 = 0) -> ProcessCounters {
    ProcessCounters(
        uptimeNanoseconds: uptime, cpuTimeNanoseconds: cpu, diskReadBytes: read,
        diskWrittenBytes: 0, energyNanojoules: energy
    )
}

/// A child process that ends when the test does.
private func withChild<T>(_ path: String, _ arguments: [String], _ body: (Process) throws -> T) throws -> T {
    let child = Process()
    child.executableURL = URL(filePath: path)
    child.arguments = arguments
    child.standardOutput = FileHandle.nullDevice
    try child.run()
    defer {
        child.terminate()
        child.waitUntilExit()
    }
    return try body(child)
}

@Suite struct ProcessRateTests {
    @Test func ratesUseElapsedTime() throws {
        let rates = try #require(ProcessRates(
            from: counters(at: 1_000_000_000),
            to: counters(at: 1_500_000_000, cpu: 1_000_000_000, read: 512, energy: 250_000_000)
        ))
        #expect(rates.cpuUsage == 2)
        #expect(rates.diskReadBytesPerSecond == 1024)
        #expect(rates.powerWatts == 0.5)
    }

    @Test func noElapsedTimeHasNoRate() {
        #expect(ProcessRates(from: counters(at: 5), to: counters(at: 5, cpu: 1)) == nil)
    }

    @Test func aCounterThatGoesBackHasNoRate() {
        #expect(ProcessRates(from: counters(at: 0, cpu: 10), to: counters(at: 10, cpu: 5)) == nil)
        #expect(ProcessRates(from: counters(at: 0, energy: 10), to: counters(at: 10, energy: 5)) == nil)
    }
}

@Suite struct ProcessCollectorTests {
    @Test func errorsKeepTheirMeaning() {
        #expect(ProcessTable.UsageError(code: EPERM).result == .restricted)
        #expect(ProcessTable.UsageError(code: ESRCH).result == .exited)
        #expect(ProcessTable.UsageError(code: EINVAL).result == .failed(errno: EINVAL))
    }

    @Test func firstCollectionHasNoRatesOrLifecycleEvents() throws {
        var collector = ProcessCollector()
        let result = try collector.collect()
        let own = try #require(result.processes.first { $0.identity.pid == getpid() })
        let metrics = try #require(own.metrics.value)
        #expect(metrics.cpuUsage == nil)
        #expect(metrics.physicalFootprintBytes > 0)
        #expect(result.started.isEmpty && result.exited.isEmpty)
    }

    @Test(.enabled(if: getuid() != 0)) func launchdIsRestrictedButListed() throws {
        var collector = ProcessCollector()
        let launchd = try #require(try collector.collect().processes.first { $0.identity.pid == 1 })
        #expect(launchd.metrics == .restricted)
        #expect(launchd.executablePath == "/sbin/launchd")
    }

    @Test func seesAChildStartAndExit() throws {
        var collector = ProcessCollector()
        _ = try collector.collect()
        let identity = try withChild("/bin/sleep", ["30"]) { child in
            let result = try collector.collect()
            let sample = try #require(result.processes.first { $0.identity.pid == child.processIdentifier })
            #expect(sample.parentPID == getpid())
            #expect(result.started.contains(sample.identity))
            return sample.identity
        }
        let result = try collector.collect()
        #expect(result.exited.contains(identity))
        #expect(!result.processes.contains { $0.identity == identity })
    }

    @Test func execReplacesTheName() throws {
        var collector = ProcessCollector()
        try withChild("/bin/sh", ["-c", "sleep 0.3; exec sleep 30"]) { child in
            func name() throws -> String? {
                try collector.collect().processes.first { $0.identity.pid == child.processIdentifier }?.name
            }
            #expect(try name() != "sleep")
            var latest = try name()
            for _ in 0..<50 where latest != "sleep" {
                usleep(100_000)
                latest = try name()
            }
            #expect(latest == "sleep")
        }
    }

    /// Catches a wrong time unit, which would be off by a factor of 41.
    @Test func measuresABusyChildAgainstWait4() throws {
        var pid: pid_t = 0
        var arguments: [UnsafeMutablePointer<CChar>?] = ["sh", "-c", "while :; do :; done"].map { (text: String) in strdup(text) }
        arguments.append(nil)
        defer { arguments.forEach { free($0) } }
        let spawned = posix_spawn(&pid, "/bin/sh", nil, nil, &arguments, environ)
        try #require(spawned == 0)
        usleep(500_000)
        let usage = ProcessTable.usage(pid: pid)
        kill(pid, SIGKILL)
        var status: Int32 = 0
        var final = rusage()
        wait4(pid, &status, 0, &final)

        let measured = Double(try usage.get().counters.cpuTimeNanoseconds) / 1e9
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1e6 }
        let reference = seconds(final.ru_utime) + seconds(final.ru_stime)
        #expect(measured > 0)
        // The child ran a little longer after it was measured, and counters lag by up to 10 ms.
        #expect(measured <= reference + 0.001)
        #expect(measured >= reference * 0.5)
    }
}

@Suite struct ProcessInspectorTests {
    private func ownIdentity() throws -> ProcessIdentity {
        try #require(try ProcessTable.entry(pid: getpid())).identity
    }

    @Test func findsANamedBusyThread() throws {
        final class Flag: @unchecked Sendable { let done = DispatchSemaphore(value: 0) }
        let flag = Flag()
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            while clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start < 100_000_000 {}
            ready.signal()
            flag.done.wait()
        }
        thread.name = "darwinscope-test"
        thread.start()
        ready.wait()
        defer { flag.done.signal() }

        let detail = try ProcessInspector.inspect(ownIdentity())
        let found = try #require(detail.threads.first { $0.name == "darwinscope-test" })
        // Confirms that thread times are nanoseconds and not ticks.
        let total = found.userTimeNanoseconds + found.systemTimeNanoseconds
        #expect((90_000_000...200_000_000).contains(total))
    }

    @Test func aReusedPIDIsNotRunning() throws {
        var stale = try ownIdentity()
        stale.startTimeMicroseconds -= 1
        #expect(throws: ProcessInspectionError.notRunning) { try ProcessInspector.inspect(stale) }
    }

    // Checked on the mapping alone: tests inspect only processes that they create.
    @Test func errorsKeepTheirMeaning() {
        #expect(ProcessInspector.error(EPERM) == .permissionDenied)
        #expect(ProcessInspector.error(ESRCH) == .notRunning)
        #expect(ProcessInspector.error(EINVAL) == .systemError(errno: EINVAL))
    }
}
