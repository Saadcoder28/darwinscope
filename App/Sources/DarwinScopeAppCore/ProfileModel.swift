import DarwinScopeTelemetry
import Foundation
import Observation

/// A program the app offers to profile. Only programs from a fixed list can be started.
public struct ProfileTarget: Sendable, Hashable, Identifiable {
    public var title: String
    public var summary: String
    public var program: URL
    public var arguments: [String]

    public var id: String { title }

    public init(title: String, summary: String, program: URL, arguments: [String]) {
        self.title = title
        self.summary = summary
        self.program = program
        self.arguments = arguments
    }

    /// DarwinScope's own test programs, which are built along with the app.
    public static func testPrograms(in folder: URL) -> [ProfileTarget] {
        [
            ProfileTarget(
                title: "Changing phases",
                summary: "Runs 20 small functions. Every few seconds it changes which ones take the time.",
                program: folder.appending(path: "PhaseWorkload"), arguments: ["visible", "1"]
            ),
            ProfileTarget(
                title: "Algorithms",
                summary: "Sorts, compresses, hashes, multiplies and counts, in changing proportions.",
                program: folder.appending(path: "AlgorithmWorkload"), arguments: ["1"]
            ),
            ProfileTarget(
                title: "Steady split",
                summary: "Divides its work between two functions, 75% in work_a and 25% in work_b, and never changes.",
                program: folder.appending(path: "SyntheticWorkload"), arguments: ["75"]
            ),
        ]
    }
}

/// Owns the current profile and everything the Profile screen shows.
@MainActor
@Observable
public final class ProfileModel {
    public enum Status: Sendable, Hashable {
        case idle, running
        case finished(ProfileReport.Ending)
        /// Ended by the person. The report covers the time until then.
        case stopped
        case failed(String)
    }

    public static let methods: [SamplingMethod] = [.adaptive, .fixed(rate: 100), .fixed(rate: 1000)]
    public static let lengths: [Double] = [10, 30, 60, 300]

    public let targets: [ProfileTarget]
    public var target: ProfileTarget
    public var method: SamplingMethod = .adaptive
    public var seconds: Double = 30

    public private(set) var status: Status = .idle
    public private(set) var report: ProfileReport?
    /// Samples per second between one report and the next.
    public private(set) var rates: [TimePoint] = []

    @ObservationIgnored private let source: any ProfileSource
    @ObservationIgnored private var session: Task<Void, Never>?
    /// Counts the runs. What an earlier run still sends must not touch the current one.
    @ObservationIgnored private var run = 0
    /// When the program started, as near as the first report tells.
    @ObservationIgnored private var startDate = Date()

    /// - Parameter targets: at least one.
    public init(source: any ProfileSource, targets: [ProfileTarget]) {
        self.source = source
        self.targets = targets
        target = targets[0]
    }

    public func start() {
        guard status != .running else { return }
        report = nil
        rates = []
        status = .running
        run += 1
        let current = run
        let request = ProfileRequest(program: target.program, arguments: target.arguments, method: method, seconds: seconds)
        session = Task { [source, weak self] in
            do {
                for try await report in source.profile(request) {
                    guard let self, self.isCurrent(current) else { return }
                    self.receive(report)
                }
                self?.end(current, failure: nil)
            } catch {
                self?.end(current, failure: Self.describe(error, program: request.program.lastPathComponent))
            }
        }
    }

    /// Ends the profile and the program, and keeps the result so far.
    public func stop() {
        guard status == .running else { return }
        session?.cancel()
        session = nil
        status = .stopped
    }

    func receive(_ new: ProfileReport, date: Date = Date()) {
        if report == nil { startDate = date.addingTimeInterval(-new.seconds) }
        let elapsed = new.seconds - (report?.seconds ?? 0)
        // The last report can follow the one before by an instant, too short for a rate.
        if elapsed >= 0.5 {
            let rate = Double(new.sampleCount - (report?.sampleCount ?? 0)) / elapsed
            rates.append(TimePoint(id: rates.count, x: startDate.addingTimeInterval(new.seconds), y: rate, segment: 0))
        }
        report = new
        if let ending = new.ending { status = .finished(ending) }
    }

    private func isCurrent(_ other: Int) -> Bool { other == run && status == .running }

    private func end(_ ended: Int, failure: String?) {
        guard isCurrent(ended) else { return }
        session = nil
        if let failure {
            status = .failed(failure)
        } else {
            status = .failed("The profile ended without a result.")
        }
    }

    static func describe(_ error: any Error, program: String) -> String {
        switch error as? ProfilingError {
        case .launchFailed(let errno): "Could not start \(program): \(String(cString: strerror(errno)))."
        case .notCooperating: "\(program) did not give DarwinScope access to itself, so it was ended."
        case .symbolsUnavailable: "Could not read the function names in \(program)."
        case .systemError(let mach): "Could not profile \(program): system error \(mach)."
        case nil: "Could not profile \(program): \(error)"
        }
    }
}
