import DarwinScopeTelemetry
import Foundation

/// Invented profiles for sample data, previews and tests. Starts no program.
public struct MockProfileSource: ProfileSource {
    /// Real time between reports, each of which covers one more second.
    private let pace: Duration

    public init(pace: Duration = .seconds(1)) { self.pace = pace }

    public func profile(_ request: ProfileRequest) -> AsyncThrowingStream<ProfileReport, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task { [pace] in
                for report in Self.reports(for: request) {
                    try await Task.sleep(for: pace)
                    continuation.yield(report)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static let phaseLength = 8
    private static let functions: [String?] = ["parse_input", "sort_rows", "hash_keys", "write_output", nil]
    private static let phases: [[Double]] = [
        [0.55, 0.25, 0.10, 0.06, 0.04], [0.08, 0.62, 0.20, 0.07, 0.03], [0.05, 0.12, 0.33, 0.46, 0.04],
    ]

    /// One report per second. The adaptive method samples fast for two seconds after each change.
    static func reports(for request: ProfileRequest) -> [ProfileReport] {
        var time = [Double](repeating: 0, count: functions.count), samples = [Int](repeating: 0, count: functions.count)
        let count = max(Int(request.seconds), 1)
        return (0..<count).map { second in
            let phase = phases[second / phaseLength % phases.count]
            let rate = switch request.method {
            case .adaptive: second % phaseLength < 2 ? 400.0 : 20
            case .fixed(let rate): rate
            }
            for index in functions.indices {
                time[index] += phase[index]
                samples[index] += Int((phase[index] * rate).rounded())
            }
            return ProfileReport(
                program: request.program.lastPathComponent, method: request.method, seconds: Double(second + 1),
                functions: functions.indices.map { index in
                    .init(name: functions[index], share: time[index] / Double(second + 1), currentShare: phase[index], samples: samples[index])
                }.sorted { $0.share > $1.share },
                sampleCount: samples.reduce(0, +), changeCount: second / phaseLength,
                profilerShare: 0.0002 + 0.00002 * Double(samples.reduce(0, +)) / Double(second + 1), programCores: 0.99,
                ending: second == count - 1 ? .timeUp : nil
            )
        }
    }
}
