import CDarwinShim
import Darwin
import Foundation
import Testing
@testable import DarwinScopeEngine

/// The directory with the built products, which holds the test bundle and the test programs.
let products = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent()
private final class Marker {}

/// The address ranges that the workload prints before it can be sampled.
private struct Functions {
    var ranges: [String: Range<UInt64>] = [:]

    init(_ target: StackTarget) {
        let text = String(decoding: target.output.availableData, as: UTF8.self)
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: " ")
            if fields.count == 3, let start = UInt64(fields[1]), let end = UInt64(fields[2]) {
                ranges[String(fields[0])] = start..<end
            }
        }
    }

    func names(in sample: StackSample) -> [String] {
        sample.addresses.compactMap { address in ranges.first { $0.value.contains(address) }?.key }
    }
}

extension LiveTargetTests {
    @Suite struct StackTargetTests {
        private func launch(_ arguments: String...) throws -> StackTarget {
            try StackTarget(launching: .syntheticWorkload, arguments: arguments, in: products)
        }

        @Test func readsDeepStacks() throws {
            let shallow = try launch("100", "1", "0"), deep = try launch("100", "1", "60")
            usleep(20_000)
            // The usual depth. A few samples land in the clock call, or before a frame is set up.
            func frames(_ target: StackTarget) throws -> Int {
                let depths = try (0..<51).map { _ in
                    usleep(1_000)
                    return try target.capture().first?.addresses.count ?? 0
                }
                return depths.sorted()[25]
            }
            // One more than asked, for the call that starts the work.
            #expect(try frames(deep) - frames(shallow) == 61)
        }

        @Test func readsTheCallChain() throws {
            let target = try launch("100")
            let functions = Functions(target)
            #expect(functions.ranges.count == 3)
            usleep(20_000)
            var chains = 0
            for _ in 0..<50 {
                let sample = try #require(try target.capture().first)
                // The work function, then what called it.
                if functions.names(in: sample) == ["work_a", "caller"] { chains += 1 }
                usleep(1_000)
            }
            // A few samples can land in a prologue or in the loop of the caller.
            #expect(chains >= 45)
        }

        @Test func sharesMatchTheKnownSplit() throws {
            let target = try launch("75")
            let functions = Functions(target)
            usleep(20_000)
            var inA = 0, inB = 0
            for _ in 0..<400 {
                let names = functions.names(in: try #require(try target.capture().first))
                if names.contains("work_a") { inA += 1 }
                if names.contains("work_b") { inB += 1 }
                // Random gaps: the workload is periodic, and a fixed one could follow its rhythm.
                usleep(.random(in: 500...3_500))
            }
            #expect(inA + inB >= 380)
            // Four standard errors of a share of 0.75 with 400 samples.
            #expect(abs(Double(inA) / Double(inA + inB) - 0.75) < 0.087)
        }

        @Test func samplesEveryThread() throws {
            let target = try launch("50", "4")
            usleep(50_000)
            let samples = try target.capture()
            #expect(samples.count == 4)
            #expect(Set(samples.map(\.threadID)).count == 4)
            #expect(samples.allSatisfy { !$0.addresses.isEmpty && $0.suspendedNanoseconds > 0 })
        }

        @Test func targetKeepsRunningAfterSampling() throws {
            let target = try launch("50")
            for _ in 0..<100 { _ = try target.capture() }
            let before = try ProcessTable.usage(pid: target.pid).get().counters.cpuTimeNanoseconds
            usleep(100_000)
            #expect(try ProcessTable.usage(pid: target.pid).get().counters.cpuTimeNanoseconds > before)
        }

        @Test func reportsATargetThatExited() throws {
            let target = try launch("50")
            kill(target.pid, SIGKILL)
            usleep(100_000)
            #expect(throws: StackSamplingError.targetExited) { try target.capture() }
        }

        @Test func releasingTheTargetStopsIt() throws {
            var target: StackTarget? = try launch("50")
            let pid = try #require(target?.pid)
            #expect(kill(pid, 0) == 0)
            target = nil
            #expect(kill(pid, 0) == -1)
        }

        @Test func refusesAProgramThatHandsNothingOver() throws {
            // A system program under the name of a test program.
            let directory = FileManager.default.temporaryDirectory.appending(path: "StackTargetTests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            try FileManager.default.createSymbolicLink(
                at: directory.appending(path: "SyntheticWorkload"), withDestinationURL: URL(filePath: "/bin/sleep")
            )
            #expect(throws: StackSamplingError.notCooperating) {
                try StackTarget(launching: .syntheticWorkload, arguments: ["10"], in: directory, timeout: .milliseconds(300))
            }
        }

        @Test func reportsAMissingProgram() {
            #expect(throws: StackSamplingError.launchFailed(errno: ENOENT)) {
                try StackTarget(launching: .syntheticWorkload, in: URL(filePath: "/nonexistent"))
            }
        }

        @Test func workloadRefusesToRunOnItsOwn() throws {
            let process = Process()
            process.executableURL = products.appending(path: "SyntheticWorkload")
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 1)
        }

        @Test func neverSuspendsItsOwnThreads() {
            var frames: [UInt64] = [0], count: UInt32 = 0, link: UInt64 = 0, suspended: UInt64 = 0
            #expect(ds_capture_stack(mach_task_self_, mach_thread_self(), &frames, 1, &count, &link, &suspended) == KERN_INVALID_ARGUMENT)
        }
    }
}
