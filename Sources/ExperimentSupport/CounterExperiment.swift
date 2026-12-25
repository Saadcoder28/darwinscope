import Darwin
import DarwinScopeEngine
import Foundation

/// The small second experiment: sampling process counters. Sections 3 and 5 of
/// docs/research/experiment-methodology.md.
public enum CounterExperiment {
    /// One reading of every process, in the order of their numbers.
    struct Round: Sendable, Codable {
        var uptimeNanoseconds: [UInt64] = []
        /// Since each process started. The kernel updates it late, by up to about 11 ms.
        var cpuNanoseconds: [UInt64] = []
    }

    /// C1: starts our own bursty processes and reads all of their counters at a fixed interval.
    ///
    /// Saves <id>.log with what the processes say they did, and <id>.reads.jsonl with one `Round`
    /// per line.
    public static func readBursts(
        seed: Int, processes: Int = 50, interval: Double = 0.05, seconds: Double = 130, programs: URL, directory: URL
    ) throws {
        let id = "C1-\(seed)", log = directory.appending(path: "\(id).log")
        // Appending, so that the processes do not overwrite each other's lines.
        let descriptor = open(log.path(percentEncoded: false), O_WRONLY | O_CREAT | O_TRUNC | O_APPEND | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var children: [Process] = []
        defer { for child in children { kill(child.processIdentifier, SIGKILL) } }
        for number in 0..<processes {
            let child = Process()
            child.executableURL = programs.appending(path: "BurstWorkload")
            child.arguments = ["\(seed)", "\(number)"]
            child.environment = [:]
            child.standardOutput = output
            try child.run()
            children.append(child)
        }

        let writer = try LineWriter<Round>(directory.appending(path: "\(id).reads.jsonl"))
        let timer = PreciseTimer()
        let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), step = UInt64(interval * 1e9)
        for round in 0...Int((seconds / interval).rounded()) {
            timer.wait(until: start + UInt64(round) * step)
            var readings = Round()
            for child in children {
                guard let reading = CounterReader.read(pid: child.processIdentifier) else { throw CounterExperimentError.processEnded }
                readings.uptimeNanoseconds.append(reading.uptimeNanoseconds)
                readings.cpuNanoseconds.append(reading.cpuNanoseconds)
            }
            writer.append(readings)
        }
        try writer.finish()
    }

    /// H3: what it costs to read the counters of every process that may be read. Totals only.
    public struct Cost: Sendable, Codable {
        public var rounds: Int
        public var intervalSeconds: Double
        public var wallNanoseconds: UInt64
        /// Mean number of processes read per round.
        public var processes: Double
        /// CPU time of the reading thread. Listing the processes comes on top.
        public var readingNanoseconds: UInt64
        public var listingNanoseconds: UInt64

        /// Reading alone, one core being 1.
        public var readingShare: Double { Double(readingNanoseconds) / Double(wallNanoseconds) }
        public var listingShare: Double { Double(listingNanoseconds) / Double(wallNanoseconds) }
    }

    /// Lists the processes once a second, and reads the counters in every round.
    public static func measureCost(interval: Double = 0.1, seconds: Double = 60) throws -> Cost {
        let rounds = Int((seconds / interval).rounded()), step = UInt64(interval * 1e9)
        let perListing = max(Int((1 / interval).rounded()), 1)
        var pids: [Int32] = [], read = 0, reading: UInt64 = 0, listing: UInt64 = 0
        func cpu() -> UInt64 { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }
        let timer = PreciseTimer()
        let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        for round in 0..<rounds {
            timer.wait(until: start + UInt64(round) * step)
            let before = cpu()
            if round % perListing == 0 { pids = try CounterReader.readableProcesses() }
            let listed = cpu()
            for pid in pids where CounterReader.read(pid: pid) != nil { read += 1 }
            listing += listed - before
            reading += cpu() - listed
        }
        timer.wait(until: start + UInt64(rounds) * step)
        return Cost(
            rounds: rounds, intervalSeconds: interval, wallNanoseconds: clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start,
            processes: Double(read) / Double(rounds), readingNanoseconds: reading, listingNanoseconds: listing
        )
    }
}

public enum CounterExperimentError: Error { case processEnded }
