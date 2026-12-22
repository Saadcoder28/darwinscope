import Darwin
import ExperimentSupport
import Foundation
import SamplingPolicies
import Testing
@testable import DarwinScopeEngine

extension LiveTargetTests {
    @Suite struct WorkloadTests {
        /// These seeds start with two phases of about a second each, so that a short run sees whole ones.
        private static let programs: [(TestProgram, [String])] = [
            (.phaseWorkload, ["visible", "24"]), (.phaseWorkload, ["hidden", "24"]), (.algorithmWorkload, ["129"]),
            (.phaseWorkload, ["steady", "24"]),
        ]

        /// Profiles a workload and returns its log with everything that was seen.
        private func profile(
            _ program: TestProgram, _ arguments: [String], seconds: Double, rate: Double = 500
        ) throws -> (log: WorkloadLog, windows: [ProfileWindow], names: [String], profile: [String: Double]) {
            let target = try StackTarget(launching: program, arguments: arguments, in: products)
            let output = WorkloadOutput(target.output)
            let profiler = try StackProfiler(
                target, policy: PolicyConfiguration(kind: .fixedSegments, fixedRate: rate), functions: Set(output.log.functions)
            )
            var windows: [ProfileWindow] = []
            try profiler.run(for: .seconds(seconds)) { windows.append($0) }
            kill(target.pid, SIGKILL)
            return (output.finish(), windows, profiler.functions, profiler.profile)
        }

        @Test(arguments: programs)
        func samplesMatchTheLoggedTruth(program: TestProgram, arguments: [String]) throws {
            let result = try profile(program, arguments, seconds: 3)
            var compared = 0
            for phase in result.log.phases {
                guard let truth = phase.totals.last else { continue }
                let samples = result.windows.flatMap(\.samples).filter {
                    $0.uptimeNanoseconds >= phase.begin && $0.uptimeNanoseconds < truth.uptimeNanoseconds
                }
                guard samples.count >= 50 else { continue }
                compared += 1
                let total = truth.cpuNanoseconds.reduce(0, +)
                // The work follows the intended shares roughly; the measured ones are the truth.
                let drift = zip(truth.cpuNanoseconds, phase.intended).reduce(0) { $0 + abs($1.0 / total - $1.1) }
                #expect(drift < 0.35, "\(program) drift")
                // Reading the clock must stay below 1% of the time.
                #expect(truth.clockReadings * result.log.clockNanoseconds < 0.01 * total)
                // Units are done wherever time was spent.
                #expect(zip(truth.cpuNanoseconds, truth.units).allSatisfy { $0 == 0 || $1 > 0 })

                var error = 0.0
                for (index, name) in result.log.functions.enumerated() {
                    let seen = samples.count { result.names[$0.function] == name }
                    error += abs(Double(seen) / Double(samples.count) - truth.cpuNanoseconds[index] / total)
                }
                // With n samples of k functions, noise alone averages at most sqrt(k / n). GitHub's
                // virtual machines reach only about 120 of the 500 samples per second.
                let noise = (Double(result.log.functions.count) / Double(samples.count)).squareRoot()
                #expect(error < noise + 0.1, "\(program) sampled against measured")
            }
            #expect(compared > 0)
        }

        /// S4 spends much of its time in small library routines without a frame of their own, which
        /// hide the timed function that called them. This seed uses algorithm_count a lot, where it
        /// once cost 13 of 79 percentage points.
        @Test func timeInLibrariesCountsForTheCaller() throws {
            let result = try profile(.algorithmWorkload, ["9102"], seconds: 5)
            let samples = result.windows.flatMap(\.samples)
            try #require(samples.count >= 200)
            #expect(Double(samples.count { $0.function == 0 }) / Double(samples.count) < 0.02)
        }

        /// The premise of the experiment: S1 shows its phase changes in the counters and S2 does not.
        @Test(.enabled("Virtual machines have no counters") { try Sysctl.integer("kern.hv_vmm_present") == 0 })
        func onlyVisiblePhasesMoveTheCounters() throws {
            func change(_ kind: String) throws -> Double {
                let result = try profile(.phaseWorkload, [kind, "24"], seconds: 3, rate: 10)
                let ratios = result.log.phases.filter(\.isFinished).compactMap { $0.instructionsPerCycle(in: result.windows) }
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
            #expect(log.phases.first?.isFinished == false)
            #expect(abs((log.phases.first?.intended.reduce(0, +) ?? 0) - 1) < 0.001)
        }
    }
}
