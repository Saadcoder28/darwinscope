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
      trial also takes [--seconds <n>] [--no-wait], and native-trial [--no-wait].
      native and native-trial record our own workload S4 with Apple's xctrace. macOS may ask for
      permission, so run native-trial with the Mac's owner present. native also takes
      [--no-prompt], for when they have seen xctrace's warnings and agreed to skip them.
  ExperimentRunner choose <data directory> <tuned file> [--round <0 to 3>]
      Chooses target sample counts, corrected with the results of that verify round.
  ExperimentRunner bursts <data directory> [--seconds <n>] [--no-wait]
      Workload C1: 50 bursty processes of ours, read every 50 ms, on seeds 8001 to 8003.
      With --seconds it is a trial, on seed 9101.
  ExperimentRunner counter-cost <data directory> [--seconds <n>] [--no-wait]
      What reading the counters of all processes 10 times a second costs. Saves totals only.
  ExperimentRunner own-cost <data directory> [--app <executable>] [--seconds <n>] [--no-wait]
      What dscope and the app cost themselves: every condition 3 times, 120 s each. With
      --seconds or --no-wait it is a trial of one round. The app opens its window, so ask the
      Mac's owner first and leave the display on.
  ExperimentRunner soak <data directory> --seconds <n> [--app <executable>] [--no-wait]
      One long run of dscope, saving history, and the app side by side, to see whether their
      memory use grows. A reading every 10 s. Below 3 hours, or with --no-wait, it is a trial.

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
    var tail: Int
    var prompts: Bool
    var quietReadings: [Double]
    var directory: URL
}

struct Options {
    var positional: [String] = []
    var tuned: URL?
    var app: URL?
    var round = 0
    var seconds: Int?
    var waits = true
    var prompts = true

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
            case "--app": app = URL(filePath: value(argument))
            case "--round": round = number(argument)
            case "--seconds": seconds = number(argument)
            case "--no-wait": waits = false
            case "--no-prompt": prompts = false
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

/// What every session that produces results has to meet.
func requireCommittedRelease(_ machine: [String: String]) {
    guard machine["build"] == "release" else { fail("Build with -c release.") }
    guard machine["uncommittedChanges"] == "no", machine["commit"] != "" else {
        fail("Commit everything first, tuned values included, so that the results can be traced to the code.")
    }
}

/// Makes the directory for a stage and notes the machine there. Returns it with the current time.
func startSession(_ name: String, in data: String, _ machine: [String: String]) throws -> (directory: URL, time: String) {
    let directory = URL(filePath: data).appending(path: name)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let time = "\(Int(Date().timeIntervalSince1970))"
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(machine).write(to: directory.appending(path: "session-\(time).json"))
    return (directory, time)
}

func runCounters(_ options: Options) throws {
    guard options.positional.count == 2 else { fail(usage) }
    let isTrial = options.seconds != nil || !options.waits, machine = machineDescription()
    if !isTrial { requireCommittedRelease(machine) }
    let name = options.positional[0], directory = try startSession(isTrial ? "\(name)-trial" : name, in: options.positional[1], machine).directory
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    func wait() throws -> [Double] { options.waits ? try QuietCheck.wait() : [] }

    if name == "counter-cost" {
        let readings = try wait(), cost = try CounterExperiment.measureCost(seconds: Double(options.seconds ?? 60))
        try encoder.encode(cost).write(to: directory.appending(path: "cost.json"))
        try encoder.encode(readings).write(to: directory.appending(path: "quiet.json"))
        print(String(format: "%.0f processes: reading %.3f%% of a core, listing them once a second %.3f%%",
                     cost.processes, 100 * cost.readingShare, 100 * cost.listingShare))
        return
    }
    for seed in isTrial ? 9101...9101 : 8001...8003 {
        let marker = directory.appending(path: "C1-\(seed).quiet.json")
        // Written last, so a run with this file is complete.
        if FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)) { continue }
        let readings = try wait()
        try CounterExperiment.readBursts(
            seed: seed, seconds: Double(options.seconds ?? 130),
            programs: Bundle.main.executableURL!.deletingLastPathComponent(), directory: directory
        )
        try encoder.encode(readings).write(to: marker)
        print("C1 seed \(seed): done")
    }
}

/// Keeps the Mac awake for as long as the body runs, and the display on if a window has to be drawn.
func awake(withDisplay: Bool, _ body: () throws -> Void) rethrows {
    let options: ProcessInfo.ActivityOptions = withDisplay ? [.userInitiated, .idleDisplaySleepDisabled] : [.userInitiated, .idleSystemSleepDisabled]
    let activity = ProcessInfo.processInfo.beginActivity(options: options, reason: "Experiment")
    defer { ProcessInfo.processInfo.endActivity(activity) }
    try body()
}

func megabytes(_ bytes: Double) -> String { String(format: "%.1f MB", bytes / 1_048_576) }

func runOwnCost(_ options: Options) throws {
    guard options.positional.count == 2 else { fail(usage) }
    let isTrial = options.seconds != nil || !options.waits, machine = machineDescription()
    if !isTrial { requireCommittedRelease(machine) }
    let directory = try startSession(isTrial ? "own-cost-trial" : "own-cost", in: options.positional[1], machine).directory
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    try awake(withDisplay: options.app != nil) {
        for (id, condition) in OwnCost.plan(rounds: isTrial ? 1 : 3, app: options.app != nil) {
            let file = directory.appending(path: "\(id).json")
            // Written last and in one step, so a run with this file is complete.
            if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) { continue }
            let quiet = options.waits ? try QuietCheck.wait() : []
            var record = OwnCost.Record(condition: condition, startedAt: Date(), quietReadings: quiet)
            let subject = try OwnCost.Subject(condition, programs: Bundle.main.executableURL!.deletingLastPathComponent(), app: options.app)
            // Starting up is not part of the lasting cost.
            Thread.sleep(forTimeInterval: isTrial ? 2 : 30)
            try subject.arrange()
            try OwnCost.watch([subject], seconds: options.seconds ?? 120, every: isTrial ? 1 : 5) { record.readings.append($1) }
            try encoder.encode(record).write(to: file, options: .atomic)
            print(String(format: "\(id): %.2f%% of a core, %.1f mW, %.1f wake-ups/s, ", 100 * record.cpuShare, 1000 * record.watts, record.wakeupsPerSecond)
                + megabytes(record.medianFootprintBytes))
            fflush(stdout)
        }
    }
}

func runSoak(_ options: Options) throws {
    guard options.positional.count == 2, let seconds = options.seconds, seconds >= 40 else { fail(usage) }
    let isTrial = seconds < 3 * 3600 || !options.waits, machine = machineDescription()
    if !isTrial { requireCommittedRelease(machine) }
    let (directory, time) = try startSession(isTrial ? "soak-trial" : "soak", in: options.positional[1], machine)
    try awake(withDisplay: options.app != nil) {
        if options.waits { _ = try QuietCheck.wait() }
        let conditions: [OwnCost.Condition] = [.dscopeSaving] + (options.app == nil ? [] : [.appVisible])
        let subjects = try conditions.map {
            try OwnCost.Subject($0, programs: Bundle.main.executableURL!.deletingLastPathComponent(), app: options.app)
        }
        Thread.sleep(forTimeInterval: 2)
        for subject in subjects { try subject.arrange() }
        // Every reading goes to the file at once, so that a stop loses nothing.
        let files = try conditions.map { condition in
            let file = directory.appending(path: "\(condition.rawValue)-\(time).readings.jsonl")
            try Data().write(to: file)
            return try FileHandle(forWritingTo: file)
        }
        var footprints = conditions.map { _ in [Double]() }
        let encoder = JSONEncoder()
        try OwnCost.watch(subjects, seconds: seconds, every: 10) { index, reading in
            footprints[index].append(Double(reading.footprintBytes))
            try files[index].write(contentsOf: encoder.encode(reading) + [UInt8(ascii: "\n")])
        }
        for (condition, values) in zip(conditions, footprints) {
            // A trial is too short to settle, so it only shows that the arithmetic works.
            let settling = isTrial ? values.count / 4 : OwnCost.Growth.settlingSeconds / 10
            guard let growth = OwnCost.Growth(values, settling: settling) else { continue }
            print("\(condition.rawValue): \(megabytes(growth.early)) early, \(megabytes(growth.late)) late, \(growth.isGrowing ? "GROWING" : "not growing")")
        }
    }
}

func runStage(_ stage: Stage, _ options: Options) throws {
    guard options.positional.count == 2 else { fail(usage) }
    let isTrial = stage == .trial || stage == .nativeTrial
    guard isTrial || options.waits, stage == .trial || options.seconds == nil else { fail("--seconds and --no-wait are for trials only") }
    guard stage == .native || options.prompts else { fail("--no-prompt is for native only") }
    guard stage != .verify || (1...3).contains(options.round) else { fail("verify needs --round 1, 2 or 3") }
    var machine = machineDescription()
    if !isTrial { requireCommittedRelease(machine) }
    var tuned: TunedTargets = [:]
    if let file = options.tuned { tuned = try JSONDecoder().decode(TunedTargets.self, from: Data(contentsOf: file)) }
    var runs = stage.runs
    if runs.contains(where: { $0.condition.tool != nil }) { machine["xctrace"] = output("xcrun", "xctrace", "version") }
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
    let manager = FileManager.default, (directory, now) = try startSession(name, in: options.positional[1], machine)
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
            run: run, configuration: run.condition.configuration(tuned), warmUp: options.seconds == nil ? stage.warmUp : 1,
            seconds: options.seconds ?? stage.measuredSeconds, tail: stage.tail, prompts: options.prompts,
            quietReadings: options.waits ? try QuietCheck.wait() : [], directory: directory
        )
        // A process of its own, so that every run starts with the same memory use.
        let child = Process()
        child.executableURL = Bundle.main.executableURL
        child.arguments = ["one", String(decoding: try JSONEncoder().encode(order), as: UTF8.self)]
        try child.run()
        child.waitUntilExit()
        guard child.terminationStatus == 0 else { fail("\(run.id) failed. Run the same command again to go on from here.") }
        let record = try files.readRecord()
        let cost = record.profilerShare.map { String(format: "profiler %.3f%%", 100 * $0) } ?? record.tool.map { "\($0.samples) of \($0.expectedSamples) samples" } ?? "not sampled"
        print("\(run.id): \(cost)\(record.isDisturbed ? ", disturbed" : "")\(record.tool != nil && !record.isDisturbed && record.isUnusable ? ", recording incomplete" : "")\(record.replayMatches == false ? ", REPLAY DIFFERS" : "")")
        fflush(stdout)
        return record
    }

    print("\(name): \(runs.count) runs")
    for block in Set(runs.map(\.block)).sorted() {
        let unusable = try runs.filter { $0.block == block }.filter { try perform($0).isUnusable }
        for run in unusable where stage.repeatsDisturbedRuns { _ = try perform(run.repeated) }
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
        // 30 s of quiet, and a few seconds to save and replay.
        print(String(format: "%d runs, about %.1f hours if the Mac stays quiet", runs.count, Double(runs.count * (stage.warmUp + stage.measuredSeconds + stage.tail + 33)) / 3600))
    case "run":
        options.positional.removeFirst()
        try runStage(stage(options.positional.first), options)
    case "bursts", "counter-cost": try runCounters(options)
    case "own-cost": try runOwnCost(options)
    case "soak": try runSoak(options)
    case "choose": try choose(options)
    case "one":
        guard options.positional.count == 2 else { fail(usage) }
        let order = try JSONDecoder().decode(Order.self, from: Data(options.positional[1].utf8))
        try Experiment.perform(
            order.run, order.configuration, warmUp: order.warmUp, seconds: order.seconds, tail: order.tail, quietReadings: order.quietReadings,
            programs: Bundle.main.executableURL!.deletingLastPathComponent(), files: RunFiles(order.directory, order.run.id),
            prompts: order.prompts
        )
    default: fail(usage)
    }
} catch { fail("\(error)") }
