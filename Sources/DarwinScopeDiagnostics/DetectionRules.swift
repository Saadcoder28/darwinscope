import DarwinScopeTelemetry

/// When a measurement becomes a finding. The defaults are judgement, not measured limits: high
/// enough that ordinary use stays quiet, and long enough that short bursts of work do too.
public struct DetectionRules: Sendable, Hashable {
    /// For a value that is a problem while it stays high.
    public struct Level: Sendable, Hashable {
        public var threshold: Double
        /// Seconds until it is reported, and until it becomes a warning. Nil: it stays a notice.
        public var noticeAfter: Double
        public var warningAfter: Double?

        public init(threshold: Double, noticeAfter: Double, warningAfter: Double?) {
            self.threshold = threshold
            self.noticeAfter = noticeAfter
            self.warningAfter = warningAfter
        }
    }

    /// Share of all cores.
    public var systemCPU = Level(threshold: 0.9, noticeAfter: 30, warningAfter: 300)
    /// Cores used by one process.
    public var processCPU = Level(threshold: 0.9, noticeAfter: 120, warningAfter: 600)
    /// Bytes read and written per second by one process.
    public var diskThroughput = Level(threshold: 100e6, noticeAfter: 60, warningAfter: nil)
    /// Seconds before the kernel's memory pressure is reported.
    public var memoryPressureAfter = 5.0

    /// Growth is looked at over this many steps of `growthStep` seconds.
    public var growthSteps = 10
    public var growthStep = 60.0
    /// Growth of swap over all steps, in bytes.
    public var swapGrowth = 1e9
    /// Growth of one process's memory over all steps: at least this many bytes, and at least this
    /// share of what it had before.
    public var footprintGrowth = 100e6
    public var footprintGrowthShare = 0.2
    /// How many of the steps must have grown, which tells steady growth from one large allocation.
    public var growingSteps = 8

    /// Rates are averaged over about this many seconds, so that a short dip ends nothing.
    public var smoothing = 5.0
    /// An episode goes on until the value has stayed below this share of its threshold for
    /// `endsAfter` seconds. Without both, a value near its threshold would start episode after episode.
    public var endShare = 0.8
    public var endsAfter = 10.0

    /// After this many seconds without snapshots, as in a long pause, everything ongoing is ended
    /// and detection starts afresh: nobody knows what happened in between.
    public var longestGap = 60.0

    /// Ended findings to keep.
    public var endedLimit = 50

    public init() {}
}
