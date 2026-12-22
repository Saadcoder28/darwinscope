import Darwin
import Foundation
import SamplingPolicies
import Testing
@testable import DarwinScopeEngine

/// What a workload says about itself. See WorkloadSupport.h for the format.
private struct WorkloadLog {
    struct Phase {
        var begin: UInt64
        var end: UInt64?
        var intended: [Double]
        var measured: [Double] = []
        var clockReadings = 0.0
    }

    var functions: [String] = []
    var clockNanoseconds = 0.0
    var phases: [Phase] = []

    init(_ text: String) {
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: " ").dropFirst()
            let numbers = fields.compactMap { Double($0) }
            switch line.prefix(while: { $0 != " " }) {
            case "functions": functions = fields.map(String.init)
            case "clock": clockNanoseconds = numbers[0]
            case "begin": phases.append(Phase(begin: UInt64(numbers[1]), intended: numbers.dropFirst(2).map { $0 / 1e6 }))
            case "end":
                phases[phases.count - 1].end = UInt64(numbers[1])
                phases[phases.count - 1].measured = Array(numbers.dropFirst(2).dropLast())
                phases[phases.count - 1].clockReadings = numbers.last!
            default: break
            }
        }
    }
}

extension LiveTargetTests {
    @Suite struct WorkloadTests {
        /// These seeds start with two phases of about a second each, so that a short run sees whole ones.
        private static let programs: [(TestProgram, [String])] = [
            (.phaseWorkload, ["visible", "24"]), (.phaseWorkload, ["hidden", "24"]), (.algorithmWorkload, ["129"]),
        ]

        /// Profiles a workload and returns its log with everything that was seen.
        private func profile(
            _ program: TestProgram, _ arguments: [String], seconds: Double, rate: Double = 500
        ) throws -> (log: WorkloadLog, windows: [ProfileWindow], names: [String], profile: [String: Double]) {
            let target = try StackTarget(launching: program, arguments: arguments, in: products)
            var text = target.output.availableData
            let functions = WorkloadLog(String(decoding: text, as: UTF8.self)).functions
            let profiler = try StackProfiler(
                target, policy: PolicyConfiguration(kind: .fixedSegments, fixedRate: rate), functions: Set(functions)
            )
            var windows: [ProfileWindow] = []
            try profiler.run(for: .seconds(seconds)) { windows.append($0) }
            kill(target.pid, SIGKILL)
            text += target.output.readDataToEndOfFile()
            return (WorkloadLog(String(decoding: text, as: UTF8.self)), windows, profiler.functions, profiler.profile)
        }

        @Test(arguments: programs)
        func samplesMatchTheLoggedTruth(program: TestProgram, arguments: [String]) throws {
            let result = try profile(program, arguments, seconds: 3)
            let finished = result.log.phases.filter { $0.end != nil }
            var compared = 0
            for phase in finished {
                let total = phase.measured.reduce(0, +)
                // The work follows the intended shares roughly; the measured ones are the truth.
                let drift = zip(phase.measured, phase.intended).reduce(0) { $0 + abs($1.0 / total - $1.1) }
                #expect(drift < 0.35, "\(program) drift")
                // Reading the clock must stay below 1% of the time.
                #expect(phase.clockReadings * result.log.clockNanoseconds < 0.01 * total)

                let samples = result.windows.flatMap(\.samples).filter {
                    $0.uptimeNanoseconds >= phase.begin && $0.uptimeNanoseconds < phase.end!
                }
                guard samples.count >= 200 else { continue }
                compared += 1
                var error = 0.0
                for (index, name) in result.log.functions.enumerated() {
                    let seen = samples.count { result.names[$0.function] == name }
                    error += abs(Double(seen) / Double(samples.count) - phase.measured[index] / total)
                }
                // Sampling noise alone gives up to about sqrt(20 functions / 200 samples) = 0.32.
                #expect(error < 0.35, "\(program) sampled against measured")
            }
            let counts = finished.map { phase in
                result.windows.flatMap(\.samples).count { $0.uptimeNanoseconds >= phase.begin && $0.uptimeNanoseconds < phase.end! }
            }
            #expect(compared > 0, "samples in finished phases: \(counts)")
        }

        /// The premise of the experiment: S1 shows its phase changes in the counters and S2 does not.
        @Test(.enabled("Virtual machines have no counters") { try Sysctl.integer("kern.hv_vmm_present") == 0 })
        func onlyVisiblePhasesMoveTheCounters() throws {
            func change(_ kind: String) throws -> Double {
                let result = try profile(.phaseWorkload, [kind, "24"], seconds: 3, rate: 10)
                let ratios = result.log.phases.filter { $0.end != nil }.map { phase in
                    let windows = result.windows.filter {
                        $0.endUptimeNanoseconds - $0.durationNanoseconds >= phase.begin && $0.endUptimeNanoseconds <= phase.end!
                    }
                    return Double(windows.reduce(0) { $0 + $1.instructions }) / Double(windows.reduce(0) { $0 + $1.cycles })
                }
                try #require(ratios.count >= 2)
                return abs(ratios[1] / ratios[0] - 1)
            }
            // 20% is the change that the counter policy reacts to.
            #expect(try change("visible") > 0.2)
            #expect(try change("hidden") < 0.05)
        }

        @Test func aSeedFixesThePhases() throws {
            func intended(_ seed: String) throws -> [[Double]] {
                try profile(.phaseWorkload, ["visible", seed], seconds: 1.5, rate: 10).log.phases.map(\.intended)
            }
            let first = try intended("3"), second = try intended("3")
            let common = min(first.count, second.count)
            #expect(common >= 1)
            #expect(first.prefix(common) == second.prefix(common))
            #expect(try intended("4").first != first.first)
        }

        @Test func aSteadyWorkloadHasOnePhase() throws {
            let log = try profile(.phaseWorkload, ["steady", "7"], seconds: 1).log
            #expect(log.phases.count == 1)
            #expect(log.phases.first?.end == nil)
            #expect(abs((log.phases.first?.intended.reduce(0, +) ?? 0) - 1) < 0.001)
        }
    }
}
