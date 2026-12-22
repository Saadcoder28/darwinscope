/// How processor time was divided over a sampling interval. Fractions are in 0...1 and sum to 1.
public struct CPULoad: Sendable, Hashable, Codable {
    public var user: Double
    public var system: Double
    public var nice: Double
    public var idle: Double

    public init(user: Double, system: Double, nice: Double, idle: Double) {
        self.user = user
        self.system = system
        self.nice = nice
        self.idle = idle
    }

    /// Fraction of time spent doing anything other than idling.
    public var busy: Double { user + system + nice }
}

public struct CoreLoad: Sendable, Hashable, Codable, Identifiable {
    /// Kernel processor index.
    public var index: Int
    /// `CoreCluster.level` of this core, or nil when the mapping could not be determined.
    public var clusterLevel: Int?
    public var load: CPULoad

    public var id: Int { index }

    public init(index: Int, clusterLevel: Int?, load: CPULoad) {
        self.index = index
        self.clusterLevel = clusterLevel
        self.load = load
    }
}

public struct CPUSample: Sendable, Hashable, Codable {
    /// Average over all cores, so 1.0 means every core was fully busy.
    public var total: CPULoad
    public var cores: [CoreLoad]

    public init(total: CPULoad, cores: [CoreLoad]) {
        self.total = total
        self.cores = cores
    }
}
