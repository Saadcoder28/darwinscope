import ExperimentSupport
import Foundation
import SamplingPolicies
import Testing

extension LiveTargetTests {
    @Suite struct ExperimentTests {
        @Test func aRunSavesEverything() throws {
            let directory = FileManager.default.temporaryDirectory.appending(path: "ExperimentTests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let tuned: TunedTargets = ["S1": ["50": ["target-counters": 100]], "S4": ["50": ["target-counters": 100]]]
            for run in Stage.trial.runs.prefix(5) where run.condition.policy != .fixedSegments {
                let files = RunFiles(directory, run.id), configuration = run.condition.configuration(tuned)
                try Experiment.perform(
                    run, configuration, warmUp: 1, seconds: 2, quietReadings: [], programs: products, files: files
                )
                let record = try files.readRecord()
                #expect(record.run == run)
                #expect(record.targetShares.count == 2)
                #expect(record.targetShares.allSatisfy { $0 > 0 && $0 < 1.1 })
                let log = try WorkloadLog(String(contentsOf: directory.appending(path: "\(run.id).log"), encoding: .utf8))
                #expect(log.unitNanoseconds.count == log.functions.count)
                #expect(!log.phases.isEmpty)
                if configuration == nil {
                    #expect(record.replayMatches == nil && record.profilerShare == nil)
                } else {
                    #expect(record.replayMatches == true)
                    #expect(try #require(record.profilerShare) > 0)
                    let windows = try files.readWindows()
                    let estimates = try String(contentsOf: directory.appending(path: "\(run.id).estimates.jsonl"), encoding: .utf8)
                    #expect(windows.count > 20)
                    #expect(estimates.split(separator: "\n").count == windows.count)
                }
            }
        }
    }
}
