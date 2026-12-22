import SamplingPolicies
import Testing
@testable import ExperimentSupport

struct PlanTests {
    @Test(arguments: [(Stage.trace, 20), (.floor, 4), (.baseline, 24), (.verify, 36), (.pilot, 12), (.first, 170), (.second, 80), (.sustained, 1)])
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
