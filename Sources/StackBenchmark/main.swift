// Measures the cost of one stack sample, on the synthetic workload. Run in release mode:
//   swift run -c release StackBenchmark [samples, default 5000]
import Darwin
import DarwinScopeEngine
import Foundation

let count = CommandLine.arguments.dropFirst().first.flatMap { Int($0) } ?? 5000
let directory = Bundle.main.executableURL!.deletingLastPathComponent()

func percentile(_ values: [UInt64], _ p: Double) -> Double {
    let sorted = values.sorted()
    return Double(sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))]) / 1000
}

func report(_ label: String, _ values: [UInt64]) {
    print(String(format: "  %@: median %.1f us, p99 %.1f us", label, percentile(values, 0.5), percentile(values, 0.99)))
}

for (threads, depth) in [(1, 0), (1, 10), (1, 30), (1, 60), (1, 120), (8, 0)] {
    let target = try StackTarget(launching: .syntheticWorkload, arguments: ["50", "\(threads)", "\(depth)"], in: directory)
    usleep(100_000)
    var cpu: [UInt64] = [], wall: [UInt64] = [], suspended: [UInt64] = []
    var frames = 0
    for _ in 0..<max(count, 1) {
        let cpuBefore = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID), wallBefore = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let samples = try target.capture()
        wall.append(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - wallBefore)
        cpu.append(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpuBefore)
        suspended += samples.map(\.suspendedNanoseconds)
        frames += samples.reduce(0) { $0 + $1.addresses.count }
        usleep(.random(in: 500...1500))
    }
    print("\(threads) thread(s), \(wall.count) captures, \(Double(frames) / Double(suspended.count)) frames per stack on average")
    report("profiler CPU per capture", cpu)
    report("wall time per capture", wall)
    report("time each thread was stopped", suspended)
}
