// Checks how instructions per cycle, the adaptive policy's trigger, behave on this Mac before the
// experiments of docs/research/experiment-methodology.md. Run in release mode on a quiet Mac:
//
//   CounterCheck steady <raw file> [first seed] [seeds] [seconds per block]
//     On S3, which never changes: does sampling fast disturb the counters, and how often does the
//     trigger see a change where there is none?
//   CounterCheck changes <raw file> [first seed] [seeds] [seconds per seed]
//     On S1 and S4: how far does each change of phase move the counters, and does the trigger see it?
//
// The raw file gets every window as JSON. Experiments must not use the seeds of these checks.
import DarwinScopeEngine
import ExperimentSupport
import Foundation
import SamplingPolicies

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 2, ["steady", "changes"].contains(arguments[0]) else {
    print("usage: CounterCheck steady|changes <raw file> [first seed] [seeds] [seconds]")
    exit(64)
}
let numbers = arguments.dropFirst(2).compactMap { Int($0) }
func option(_ index: Int, _ standard: Int) -> Int { index < numbers.count ? max(numbers[index], 1) : standard }
let firstSeed = option(0, 9001), seeds = option(1, 3)
let directory = Bundle.main.executableURL!.deletingLastPathComponent()

struct Run: Codable {
    var workload: String
    var seed: Int
    var rate: Double
    var windows: [ProfileWindow] = []
    var log: WorkloadLog?

    var instructionsPerCycle: Double {
        Double(windows.reduce(0) { $0 + $1.instructions }) / Double(windows.reduce(0) { $0 + $1.cycles })
    }
}

func sample(_ target: StackTarget, _ run: inout Run, seconds: Int) throws {
    let profiler = try StackProfiler(target, policy: PolicyConfiguration(kind: .fixedSegments, fixedRate: run.rate))
    var windows: [ProfileWindow] = []
    try profiler.run(for: .seconds(seconds)) { windows.append($0) }
    run.windows = windows
}

/// Written before anything is computed, so that a problem there does not lose the data.
func save(_ runs: [Run]) throws { try JSONEncoder().encode(runs).write(to: URL(filePath: arguments[1])) }

func checkSteady() throws {
    let rates = [10.0, 1000.0], seconds = option(2, 5)
    var runs: [Run] = []
    for seed in firstSeed..<firstSeed + seeds {
        let target = try StackTarget(launching: .phaseWorkload, arguments: ["steady", "\(seed)"], in: directory)
        let output = WorkloadOutput(target.output)
        usleep(500_000)
        // Both rates on the same process, taking turns to go first, so that slow drift cancels out.
        for rate in rates + rates.reversed() {
            var run = Run(workload: "steady", seed: seed, rate: rate)
            try sample(target, &run, seconds: seconds)
            runs.append(run)
        }
        kill(target.pid, SIGKILL)
        runs[runs.count - 1].log = output.finish()
    }
    try save(runs)

    for seed in firstSeed..<firstSeed + seeds {
        let blocks = rates.map { rate in
            runs.filter { $0.seed == seed && $0.rate == rate }.map(\.instructionsPerCycle)
        }
        let means = blocks.map { $0.reduce(0, +) / Double($0.count) }
        let each = blocks.map { $0.map { String(format: "%.3f", $0) }.joined(separator: " ") }
        print(String(format: "seed %d: instructions per cycle %@ at 10/s, %@ at 1000/s, difference %+.2f%%",
                     seed, each[0], each[1], 100 * (means[1] / means[0] - 1)))
    }
    for rate in rates {
        let matching = runs.filter { $0.rate == rate }, windows = matching.flatMap(\.windows)
        let time = Double(windows.reduce(0) { $0 + $1.durationNanoseconds }) / 1e9
        let deviations = matching.flatMap { run in
            run.windows.filter { $0.cycles > 0 }.map {
                abs(Double($0.instructions) / Double($0.cycles) / run.instructionsPerCycle - 1)
            }
        }.sorted()
        print(String(format: "%.0f/s: %.0f s, %.0f samples/s reached, false changes: %d from counters, %d from stacks",
                     rate, time, Double(windows.reduce(0) { $0 + $1.samples.count }) / time,
                     windows.count { $0.change == .counters }, windows.count { $0.change == .stacks }))
        if let largest = deviations.last {
            print(String(format: "  single windows differ from their block by %.1f%% at the median, %.1f%% at p99, %.1f%% at most",
                         100 * deviations[deviations.count / 2], 100 * deviations[deviations.count * 99 / 100], 100 * largest))
        }
    }
}

func checkChanges() throws {
    let workloads: [(String, TestProgram, [String])] = [
        ("S1", .phaseWorkload, ["visible"]), ("S4", .algorithmWorkload, []),
    ]
    var runs: [Run] = []
    for (name, program, mode) in workloads {
        for seed in firstSeed..<firstSeed + seeds {
            let target = try StackTarget(launching: program, arguments: mode + ["\(seed)"], in: directory)
            let output = WorkloadOutput(target.output)
            var run = Run(workload: name, seed: seed, rate: 10)
            try sample(target, &run, seconds: option(2, 20))
            kill(target.pid, SIGKILL)
            run.log = output.finish()
            runs.append(run)
        }
    }
    try save(runs)

    for (name, _, _) in workloads {
        var moves: [Double] = [], seen = 0
        for run in runs where run.workload == name {
            let phases = run.log!.phases.map { ($0.begin, $0.instructionsPerCycle(in: run.windows)) }
            for (before, after) in zip(phases, phases.dropFirst()) {
                guard let old = before.1, let new = after.1 else { continue }
                // Ten windows for the trigger to fire.
                let detected = run.windows.contains {
                    $0.change == .counters && $0.endUptimeNanoseconds >= after.0 && $0.endUptimeNanoseconds < after.0 + 500_000_000
                }
                moves.append(new / old - 1)
                if detected { seen += 1 }
                print(String(format: "%@ seed %d: %.2f to %.2f, %+.0f%%%@", name, run.seed, old, new, 100 * (new / old - 1),
                             detected ? ", trigger fired" : ""))
            }
        }
        print("\(name): \(moves.count) changes, \(moves.count { abs($0) > 0.2 }) moved the counters by more than 20%, trigger fired after \(seen)")
    }
}

if arguments[0] == "steady" { try checkSteady() } else { try checkChanges() }
