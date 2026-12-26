import DarwinScopeEngine
import DarwinScopeTelemetry
import Foundation

/// `dscope profile`: samples one program and prints where its time went.
func printProfile(_ words: ArraySlice<String>) async {
    var words = words, method = SamplingMethod.adaptive, seconds = 10, top = 20, json = false
    while let option = words.first, option.hasPrefix("-") {
        words.removeFirst()
        func number(_ range: ClosedRange<Int>) -> Int {
            guard let value = words.popFirst().flatMap({ Int($0) }), range.contains(value) else {
                fail("\(option) needs a number from \(range.lowerBound) to \(range.upperBound)")
            }
            return value
        }
        switch option {
        case "--rate": method = .fixed(rate: Double(number(10...1000)))
        case "--seconds": seconds = number(1...3600)
        case "--top": top = number(1...100_000)
        case "--json": json = true
        case "--help", "-h":
            print(usage)
            exit(0)
        default: fail("unknown option \(option) for profile")
        }
    }
    guard let name = words.popFirst() else { fail("profile needs a program") }
    let program: URL
    if TestProgram(rawValue: name) != nil, let own = Bundle.main.executableURL?.resolvingSymlinksInPath() {
        program = own.deletingLastPathComponent().appending(path: name)
    } else {
        program = URL(filePath: name)
    }

    let source = LiveProfileSource { FileHandle.standardError.write($0) }
    let request = ProfileRequest(program: program, arguments: Array(words), method: method, seconds: Double(seconds))
    // Ends with the last report, also when interrupted.
    let task = Task {
        var last: ProfileReport?
        for try await report in source.profile(request) { last = report }
        return last
    }
    let sources = onInterrupt { task.cancel() }
    defer { withExtendedLifetime(sources) {} }
    do {
        guard let report = try await task.value else { stop("stopped before there was a result") }
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            print(String(decoding: try encoder.encode(report), as: UTF8.self))
        } else {
            print(describe(report, top: top))
        }
    } catch ProfilingError.notCooperating {
        stop("\(name) did not hand over access to itself, so it was ended. See ds_hand_over_task in CDarwinShim.h")
    } catch ProfilingError.launchFailed(let errno) {
        stop("cannot start \(name): \(String(cString: strerror(errno)))")
    } catch ProfilingError.symbolsUnavailable {
        stop("cannot read the functions of \(name)")
    } catch {
        stop("cannot profile \(name): \(error)")
    }
}

func describe(_ report: ProfileReport, top: Int) -> String {
    let method = switch report.method {
    case .adaptive: "adaptive sampling"
    case .fixed(let rate): "\(Int(rate)) samples per second"
    }
    let ending = switch report.ending {
    case .timeUp: ""
    case .programEnded: ", until the program ended"
    case nil: ", interrupted"
    }
    var lines = [
        String(format: "%@, %.1f s with %@%@", report.program, report.seconds, method, ending),
        String(format: "%d samples, %d changes of behavior seen, program used %.2f cores", report.sampleCount, report.changeCount, report.programCores),
        String(format: "Sampling cost %.3f%% of one core, not counting the program's pauses", report.profilerShare * 100),
        "", "   time  samples  function",
    ]
    for function in report.functions.prefix(top) {
        let samples = String(function.samples)
        lines.append(String(format: "%6.1f%%  ", function.share * 100) + String(repeating: " ", count: max(7 - samples.count, 0)) + samples + "  " + (function.name ?? "(no known function)"))
    }
    if report.functions.count > top { lines.append("and \(report.functions.count - top) more") }
    return lines.joined(separator: "\n")
}
