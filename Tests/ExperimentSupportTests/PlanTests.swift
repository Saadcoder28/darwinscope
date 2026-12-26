import Foundation
import SamplingPolicies
import Testing
@testable import ExperimentSupport

struct PlanTests {
    @Test(arguments: [(Stage.trace, 20), (.floor, 4), (.baseline, 24), (.verify, 36), (.pilot, 12), (.first, 170), (.second, 80), (.sustained, 1), (.native, 20), (.nativeTrial, 1)])
    func stagesHaveTheRunsOfTheMethodology(stage: Stage, count: Int) {
        let runs = stage.runs
        #expect(runs.count == count)
        #expect(Set(runs.map(\.id)).count == count)
        for (index, seed) in stage.seeds.enumerated() {
            // Every condition once per block, on one seed.
            let block = runs.filter { $0.block == index + 1 }
            #expect(block.allSatisfy { $0.seed == seed })
            #expect(Set(block.map(\.condition)) == Set(stage.conditions))
        }
    }

    @Test func theOrderIsRandomButRepeatable() {
        let runs = Stage.first.runs
        #expect(runs == Stage.first.runs)
        let orders = (1...10).map { block in runs.filter { $0.block == block }.map(\.condition) }
        #expect(Set(orders).count == 10)
    }

    @Test func evaluationSeedsAreUsedForNothingElse() {
        let evaluation = 1001...1010
        for stage in Stage.allCases where stage != .first && stage != .second {
            #expect(!stage.seeds.overlaps(evaluation))
        }
    }

    @Test func theComparisonUsesOnlyS4AndSeedsOfItsOwn() {
        for stage in [Stage.native, .nativeTrial] {
            #expect(stage.conditions.allSatisfy { $0.workload == .s4 })
            #expect(Stage.allCases.allSatisfy { $0 == stage || !$0.seeds.overlaps(stage.seeds) })
        }
        #expect(Stage.native.runs.filter { $0.condition.tool == .timeProfiler }.map(\.seed) == Array(1101...1105))
        #expect(Stage.native.runs.contains { $0.id.hasSuffix("-S4-time-profiler") })
        #expect(Stage.native.warmUp + Stage.native.measuredSeconds + Stage.native.tail == 150)
        #expect(Stage.nativeTrial.warmUp + Stage.nativeTrial.measuredSeconds + Stage.nativeTrial.tail == 30)
    }

    @Test func aRecordingIsAttachedToOneProcess() {
        let output = URL(filePath: "/data/a run.trace")
        let arguments = NativeTool.timeProfiler.arguments(pid: 42, seconds: 150, output: output, prompts: true)
        #expect(arguments == [
            "record", "--template", "Time Profiler", "--attach", "42", "--time-limit", "150s",
            "--notify-tracing-started", "darwinscope.recording", "--output", "/data/a run.trace",
        ])
        #expect(NativeTool.timeProfiler.arguments(pid: 42, seconds: 150, output: output, prompts: false).last == "--no-prompt")
        for tool in NativeTool.allCases {
            #expect(!tool.arguments(pid: 42, seconds: 1, output: output, prompts: false).contains("--all-processes"))
        }
    }

    @Test func onlySamplesOfOurFunctionsCount() {
        let row = #"<row><backtrace><frame id="1" name="algorithm_sort" addr="0x1"/></backtrace></row>"#
        func samples(_ text: String) -> Int { NativeTool.samples(in: Data(text.utf8), of: ["algorithm_hash", "algorithm_sort"]) }
        #expect(samples("<node>\(row)<row><backtrace ref=\"1\"/></row></node>") == 2)
        #expect(samples("<node><schema name=\"time-profile\"/></node>") == 0)
        #expect(samples(row.replacingOccurrences(of: "algorithm_sort", with: "main")) == 0)
        #expect(samples("") == 0)
    }

    @Test func policiesGetTheirSettings() throws {
        let tuned: TunedTargets = ["S1": ["25": ["target-counters": 321]]]
        let method = try #require(Condition(.s1, .targetCounters, 25).configuration(tuned))
        #expect(method.minimumRate == 12.5 && method.maximumRate == 1000 && method.targetSamples == 321)
        #expect(Condition(.s1, .targetCounters, 50).configuration(tuned) == nil)
        #expect(Condition(.s2, .fixedSegments, 50).configuration([:])?.fixedRate == 50)
        #expect(SamplingPolicy(try #require(Condition(.s1, .fixedSegments, 12.5).configuration([:]))).rate == 12.5)
        #expect(Condition(.s3, nil, 0).configuration(tuned) == nil)
    }
}
