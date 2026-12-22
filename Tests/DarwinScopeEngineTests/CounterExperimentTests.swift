@testable import ExperimentSupport
import Foundation
import Testing

extension LiveTargetTests {
    @Suite struct CounterExperimentTests {
        @Test func countersFollowTheLoggedBursts() throws {
            let directory = FileManager.default.temporaryDirectory.appending(path: "CounterExperimentTests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            // With 20 processes, 2 are active on average.
            try CounterExperiment.readBursts(seed: 9102, processes: 20, seconds: 3, programs: products, directory: directory)

            let rounds: [CounterExperiment.Round] = try RunFiles.readLines(directory.appending(path: "C1-9102.reads.jsonl"))
            #expect(rounds.count == 61)
            #expect(rounds.allSatisfy { $0.cpuNanoseconds.count == 20 })
            for (before, after) in zip(rounds, rounds.dropFirst()) {
                #expect(zip(before.cpuNanoseconds, after.cpuNanoseconds).allSatisfy { $0 <= $1 })
            }

            let log = try String(contentsOf: directory.appending(path: "C1-9102.log"), encoding: .utf8)
            var processes: Set<Int> = [], begun: [Int: Double] = [:], bursts = 0
            for line in log.split(separator: "\n") {
                let fields = line.split(separator: " ")
                try #require(fields.count == 4, "\(line)")
                let number = try #require(Int(fields[1])), cpu = try #require(Double(fields[3]))
                switch fields[0] {
                case "process":
                    processes.insert(number)
                    // The mean burst.
                    #expect((0.2e9...5e9).contains(cpu))
                case "burst": begun[number] = cpu
                case "pause":
                    let removed = begun.removeValue(forKey: number)
                    let start = try #require(removed)
                    #expect(cpu > start)
                    bursts += 1
                    // Between bursts a process uses next to nothing, so a later reading agrees.
                    let last = Double(rounds.last!.cpuNanoseconds[number])
                    #expect(last > cpu - 20e6)
                default: Issue.record("unknown line \(line)")
                }
            }
            #expect(processes == Set(0..<20))
            #expect(bursts > 0)
        }

        @Test func measuresTheCostOfReadingEveryProcess() throws {
            let cost = try CounterExperiment.measureCost(seconds: 1)
            #expect(cost.rounds == 10)
            #expect(cost.processes >= 1)
            #expect(cost.readingNanoseconds > 0 && cost.listingNanoseconds > 0)
            #expect(cost.wallNanoseconds >= 1_000_000_000)
        }
    }
}
