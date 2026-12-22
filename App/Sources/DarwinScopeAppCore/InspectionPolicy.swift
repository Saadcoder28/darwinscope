import DarwinScopeTelemetry
import Foundation

/// Decides which processes may be inspected in detail (threads, and later stacks). Basic CPU
/// and memory totals are not covered. The default allows nothing, so personal applications
/// are never inspected unless someone deliberately widens the policy.
public struct InspectionPolicy: Sendable, Hashable {
    private enum Rule: Sendable, Hashable {
        case directories([[String]])
        case sampleData
    }

    private let rule: Rule

    public static let nothing = InspectionPolicy(rule: .directories([]))
    /// For invented processes only.
    public static let sampleData = InspectionPolicy(rule: .sampleData)

    /// Allows executables inside these folders, meant for the project's own test workloads.
    /// Relative paths and the root folder are ignored.
    public static func executables(inside directories: [URL]) -> InspectionPolicy {
        InspectionPolicy(rule: .directories(
            directories.map { components($0.path(percentEncoded: false)) }.filter { $0.count > 1 }
        ))
    }

    public func allows(_ process: ProcessSample) -> Bool {
        switch rule {
        case .sampleData:
            return true
        case .directories(let directories):
            guard let path = process.executablePath else { return false }
            let executable = Self.components(path)
            return directories.contains { executable.count > $0.count && executable.starts(with: $0) }
        }
    }

    /// Compared by component, so that "/tests-other" does not count as inside "/tests".
    /// Empty for anything that is not absolute.
    private static func components(_ path: String) -> [String] {
        guard path.hasPrefix("/") else { return [] }
        return URL(filePath: path).standardizedFileURL.pathComponents
    }
}

public struct InspectionNotAllowed: Error, Hashable {}
