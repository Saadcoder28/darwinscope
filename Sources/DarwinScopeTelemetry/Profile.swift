import Foundation

/// Where profiles come from. The live engine conforms, and the app can supply its own mock.
public protocol ProfileSource: Sendable {
    /// Starts a program and samples its call stacks until the time is up, the program ends, or the
    /// stream's consumer stops iterating. The program is ended with the profile.
    ///
    /// Sends a report about once a second, each covering the whole run so far. The last one has an
    /// `ending`. A slow consumer gets only the newest report. Throws `ProfilingError`.
    func profile(_ request: ProfileRequest) -> AsyncThrowingStream<ProfileReport, any Error>
}

public struct ProfileRequest: Sendable, Hashable, Codable {
    /// The program has to be built to hand over access to itself. Any other is ended after some
    /// seconds without having been sampled.
    public var program: URL
    public var arguments: [String]
    public var method: SamplingMethod
    public var seconds: Double

    public init(program: URL, arguments: [String] = [], method: SamplingMethod = .adaptive, seconds: Double = 10) {
        self.program = program
        self.arguments = arguments
        self.method = method
        self.seconds = seconds
    }
}

public enum SamplingMethod: Sendable, Hashable, Codable {
    /// Samples fast until the profile is precise enough, then slowly until the program changes.
    case adaptive
    /// Samples per second, from 10 to 1000. Values outside are clamped.
    case fixed(rate: Double)
}

public struct ProfileReport: Sendable, Hashable, Codable {
    public struct Function: Sendable, Hashable, Codable {
        /// Nil for time in no known function of the program.
        public var name: String?
        /// Estimated share of the run so far, from 0 to 1. Time in system libraries counts for the
        /// function that called them, and so does time spent waiting. With the adaptive method
        /// this is not proportional to `samples`, because the sampling rate varies.
        public var share: Double
        /// The same since the program's behaviour last changed.
        public var currentShare: Double
        public var samples: Int

        public init(name: String?, share: Double, currentShare: Double, samples: Int) {
            self.name = name
            self.share = share
            self.currentShare = currentShare
            self.samples = samples
        }
    }

    public enum Ending: String, Sendable, Hashable, Codable {
        case timeUp, programEnded
    }

    /// File name of the program.
    public var program: String
    public var method: SamplingMethod
    public var seconds: Double
    /// Largest share first.
    public var functions: [Function]
    /// One per thread each time the program is sampled.
    public var sampleCount: Int
    /// How often the program's behaviour was seen to change.
    public var changeCount: Int
    /// CPU time of the sampling thread over the run, as a share of one core. Leaves out what
    /// stopping the program for each sample costs the program itself.
    public var profilerShare: Double
    /// CPU time of the program over the run, in cores.
    public var programCores: Double
    /// Nil while the profile is still going on.
    public var ending: Ending?

    public init(
        program: String, method: SamplingMethod, seconds: Double, functions: [Function], sampleCount: Int,
        changeCount: Int, profilerShare: Double, programCores: Double, ending: Ending? = nil
    ) {
        self.program = program
        self.method = method
        self.seconds = seconds
        self.functions = functions
        self.sampleCount = sampleCount
        self.changeCount = changeCount
        self.profilerShare = profilerShare
        self.programCores = programCores
        self.ending = ending
    }
}

public enum ProfilingError: Error, Sendable, Hashable {
    case launchFailed(errno: Int32)
    /// The program is not built to hand over access to itself.
    case notCooperating
    /// The program's functions could not be read from its file.
    case symbolsUnavailable
    case systemError(mach: Int32)
}
