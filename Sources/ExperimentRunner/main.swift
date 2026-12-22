// Runs the experiments of docs/research/experiment-methodology.md. See Experiments/README.md.
import Darwin
import ExperimentSupport
import Foundation
import SamplingPolicies

let usage = """
usage:
  ExperimentRunner plan <stage>
      Lists the runs of a stage and how long they take.
  ExperimentRunner run <stage> <data directory> [--tuned <file>] [--round <1 to 3>]
      Runs a stage, or what is left of it. The round is for verify only.
      trial also takes [--seconds <n>] [--no-wait].
  ExperimentRunner choose <data directory> <tuned file> [--round <0 to 3>]
      Chooses target sample counts, corrected with the results of that verify round.

stages: \(Stage.allCases.map(\.rawValue).joined(separator: ", "))
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

/// What the child process that does one run needs to know.
struct Order: Codable {
    var run: PlannedRun
    var configuration: PolicyConfiguration?
    var warmUp: Int
    var seconds: Int
    var quietReadings: [Double]
    var directory: URL
}

struct Options {
    var positional: [String] = []
    var tuned: URL?
    var round = 0
    var seconds: Int?
    var waits = true

    init(_ arguments: ArraySlice<String>) {
        var rest = arguments
        func value(_ name: String) -> String {
            guard let value = rest.popFirst() else { fail("\(name) needs a value\n\n\(usage)") }
            return value
        }
        func number(_ name: String) -> Int {
            guard let number = Int(value(name)), number >= 0 else { fail("\(name) needs a number\n\n\(usage)") }
            return number
        }
        while let argument = rest.popFirst() {
            switch argument {
            case "--tuned": tuned = URL(filePath: value(argument))
            case "--round": round = number(argument)
            case "--seconds": seconds = number(argument)
            case "--no-wait": waits = false
            case _ where argument.hasPrefix("--"): fail("unknown option \(argument)\n\n\(usage)")
            default: positional.append(argument)
            }
        }
    }
}

func stage(_ name: String?) -> Stage {
    guard let stage = name.flatMap(Stage.init(rawValue:)) else { fail(usage) }
    return stage
}

func output(_ command: String...) -> String {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(filePath: "/usr/bin/env")
    process.arguments = command
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Section 7, step 1. Nothing here names the Mac or its owner.
func machineDescription() -> [String: String] {
    var facts = [
        "commit": output("git", "rev-parse", "HEAD"),
        "uncommittedChanges": output("git", "status", "--porcelain").isEmpty ? "no" : "yes",
        "swift": output("swift", "--version"),
        "macOS": ProcessInfo.processInfo.operatingSystemVersionString,
        "power": MachineState.isOnMainsPower ? "mains" : "battery",
        "lowPowerMode": ProcessInfo.processInfo.isLowPowerModeEnabled ? "on" : "off",
    ]
    #if DEBUG
    facts["build"] = "debug"
    #else
    facts["build"] = "release"
    #endif
    let names = ["hw.model", "machdep.cpu.brand_string", "hw.memsize", "hw.physicalcpu", "hw.nperflevels"]
        + (0..<3).flatMap { ["hw.perflevel\($0).name", "hw.perflevel\($0).physicalcpu"] }
    for name in names { facts[name] = output("sysctl", "-n", name) }
    return facts
}

func runStage(_ stage: Stage, _ options: Options) throws {
    guard options.positional.count == 2 else { fail(usage) }
    guard stage == .trial || (options.seconds == nil && options.waits) else { fail("--seconds and --no-wait are for trial only") }
    guard stage != .verify || (1...3).contains(options.round) else { fail("verify needs --round 1, 2 or 3") }
    let machine = machineDescription()
    if stage != .trial {
        guard machine["build"] == "release" else { fail("Build with -c release.") }
        guard machine["uncommittedChanges"] == "no", machine["commit"] != "" else {
            fail("Commit everything first, tuned values included, so that the results can be traced to the code.")
        }
    }
    var tuned: TunedTargets = [:]
    if let file = options.tuned { tuned = try JSONDecoder().decode(TunedTargets.self, from: Data(contentsOf: file)) }
    var runs = stage.runs
    for run in runs where run.condition.isAdaptive && run.condition.configuration(tuned) == nil {
        fail("No tuned target for \(run.id). Pass --tuned.")
    }

    if stage == .verify {
        // What an earlier round has checked keeps its result.
        let checked = try Tuning.checkedSamples(URL(filePath: options.positional[1]), before: options.round)
        runs.removeAll { run in
            guard let samples = run.condition.configuration(tuned)?.targetSamples else { return false }
            return checked[run.condition]?.contains(samples) == true
        }
    }

    let name = stage == .verify ? "verify-\(options.round)" : stage.rawValue
    let directory = URL(filePath: options.positional[1]).appending(path: name)
    let manager = FileManager.default
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    let now = "\(Int(Date().timeIntervalSince1970))"
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(machine).write(to: directory.appending(path: "session-\(now).json"))
    // Only for as long as this program runs. The display may still turn off.
    let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Experiment")
    defer { ProcessInfo.processInfo.endActivity(activity) }

    /// Does the run unless it was done in an earlier session. Returns its record.
    func perform(_ run: PlannedRun) throws -> RunRecord {
        let files = RunFiles(directory, run.id)
        if let record = try? files.readRecord() { return record }
        // An earlier attempt without a record was cut off. Keep it, but out of the way.
        for file in try manager.contentsOfDirectory(atPath: directory.path(percentEncoded: false)) where file.hasPrefix(run.id + ".") {
            let aside = directory.appending(path: "interrupted-\(now)")
            try manager.createDirectory(at: aside, withIntermediateDirectories: true)
            try manager.moveItem(at: directory.appending(path: file), to: aside.appending(path: file))
        }
        let order = Order(
            run: run, configuration: run.condition.configuration(tuned), warmUp: options.seconds == nil ? 10 : 1,
            seconds: options.seconds ?? 120, quietReadings: options.waits ? try QuietCheck.wait() : [], directory: directory
        )
        // A process of its own, so that every run starts with the same memory use.
        let child = Process()
        child.executableURL = Bundle.main.executableURL
        child.arguments = ["one", String(decoding: try JSONEncoder().encode(order), as: UTF8.self)]
        try child.run()
        child.waitUntilExit()
        guard child.terminationStatus == 0 else { fail("\(run.id) failed. Run the same command again to go on from here.") }
        let record = try files.readRecord()
        let cost = record.profilerShare.map { String(format: "profiler %.3f%%", 100 * $0) } ?? "not sampled"
        print("\(run.id): \(cost)\(record.isDisturbed ? ", disturbed" : "")\(record.replayMatches == false ? ", REPLAY DIFFERS" : "")")
        fflush(stdout)
        return record
    }

    print("\(name): \(runs.count) runs")
    for block in Set(runs.map(\.block)).sorted() {
        let disturbed = try runs.filter { $0.block == block }.filter { try perform($0).isDisturbed }
        for run in disturbed { _ = try perform(run.repeated) }
    }
    print("\(name): finished")
}

func choose(_ options: Options) throws {
    guard options.positional.count == 3 else { fail(usage) }
    let file = URL(filePath: options.positional[2])
    let tuning = try Tuning(URL(filePath: options.positional[1]), round: options.round)
    var tuned: TunedTargets = [:]
    for condition in Stage.verify.conditions {
        let budget = Condition.name(condition.budget), policy = condition.policy!.rawValue
        let label = "\(condition.workload.rawValue) \(policy) at \(budget)/s"
        guard let choice = tuning.choose(condition) else { fail("\(label): data is missing") }
        var line = String(format: "\(label): baseline %.3f%%", 100 * choice.baselineShare)
        for check in choice.checks { line += String(format: ", \(check.samples) samples were %+.1f%% off", 100 * check.mismatch) }
        guard let target = choice.targetSamples else { fail("\(line), no target reaches it") }
        let checked = choice.checks.contains { $0.samples == target }
        print("\(line), target \(target)\(checked ? "" : ", to be checked")")
        tuned[condition.workload.rawValue, default: [:]][budget, default: [:]][policy] = target
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(tuned).write(to: file)
}

let arguments = CommandLine.arguments.dropFirst()
var options = Options(arguments)
do {
    switch arguments.first {
    case "plan":
        let stage = stage(options.positional.dropFirst().first), runs = stage.runs
        for run in runs { print("\(run.id)  seed \(run.seed)") }
        // 30 s of quiet, 130 s of sampling, and a few seconds to save and replay.
        print(String(format: "%d runs, about %.1f hours if the Mac stays quiet", runs.count, Double(runs.count) * 163 / 3600))
    case "run":
        options.positional.removeFirst()
        try runStage(stage(options.positional.first), options)
    case "choose": try choose(options)
    case "one":
        guard options.positional.count == 2 else { fail(usage) }
        let order = try JSONDecoder().decode(Order.self, from: Data(options.positional[1].utf8))
        try Experiment.perform(
            order.run, order.configuration, warmUp: order.warmUp, seconds: order.seconds, quietReadings: order.quietReadings,
            programs: Bundle.main.executableURL!.deletingLastPathComponent(), files: RunFiles(order.directory, order.run.id)
        )
    default: fail(usage)
    }
} catch { fail("\(error)") }
