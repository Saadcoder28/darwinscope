import Darwin
import DarwinScopeTelemetry
import Testing
@testable import DarwinScopeEngine

@Suite struct TimebaseTests {
    @Test func convertsAppleSiliconTicks() {
        let timebase = MachTimebase(numerator: 125, denominator: 3)
        #expect(timebase.nanoseconds(ticks: 24_000_000) == 1_000_000_000)
    }

    @Test func survivesValuesThatOverflowWhenMultiplied() {
        let timebase = MachTimebase(numerator: 125, denominator: 3)
        #expect(timebase.nanoseconds(ticks: 300_000_000_000_000_000) == 12_500_000_000_000_000_000)
        #expect(timebase.nanoseconds(ticks: .max) == .max)
    }
}

@Suite struct CPUCollectorTests {
    @Test func loadIsTheShareOfElapsedTicks() throws {
        let before = [CoreTicks(user: 100, system: 100, nice: 0, idle: 100)]
        let after = [CoreTicks(user: 150, system: 125, nice: 0, idle: 125)]
        let sample = try #require(CPUCollector.sample(from: before, to: after, clusterLevels: [0: 1]))
        #expect(sample.total == CPULoad(user: 0.5, system: 0.25, nice: 0, idle: 0.25))
        #expect(sample.cores.first?.clusterLevel == 1)
    }

    @Test func countersMayWrap() throws {
        let before = [CoreTicks(user: .max - 4, system: 0, nice: 0, idle: 0)]
        let after = [CoreTicks(user: 5, system: 0, nice: 0, idle: 10)]
        let sample = try #require(CPUCollector.sample(from: before, to: after, clusterLevels: [:]))
        #expect(sample.total.user == 0.5)
    }

    @Test func noElapsedTicksIsUnknownNotIdle() {
        let ticks = [CoreTicks(user: 1, system: 1, nice: 1, idle: 1)]
        #expect(CPUCollector.sample(from: ticks, to: ticks, clusterLevels: [:]) == nil)
    }

    @Test func aChangedCoreCountStartsOver() {
        let core = CoreTicks(user: 1, system: 1, nice: 1, idle: 1)
        #expect(CPUCollector.sample(from: [core], to: [core, core], clusterLevels: [:]) == nil)
    }

    @Test func liveLoadIsWithinBounds() throws {
        var collector = CPUCollector(clusters: HostReader.read().clusters)
        #expect(try collector.collect() == nil)
        usleep(200_000)
        let sample = try #require(try collector.collect())
        for load in sample.cores.map(\.load) + [sample.total] {
            #expect((0...1).contains(load.busy))
            #expect(abs(load.busy + load.idle - 1) < 1e-9)
        }
    }
}

@Suite struct CoreMapTests {
    let threeLevels = [
        CoreCluster(level: 0, name: "Super", logicalCoreCount: 1),
        CoreCluster(level: 1, name: "Performance", logicalCoreCount: 1),
        CoreCluster(level: 2, name: "Efficiency", logicalCoreCount: 2),
    ]

    @Test func mapsThreeLevels() {
        let map = CoreMap.levels(coreTypes: [0: "E", 1: "E", 2: "P", 3: "M"], clusters: threeLevels)
        #expect(map == [0: 2, 1: 2, 2: 0, 3: 1])
    }

    @Test func mapsTwoLevels() {
        let clusters = [
            CoreCluster(level: 0, name: "Performance", logicalCoreCount: 1),
            CoreCluster(level: 1, name: "Efficiency", logicalCoreCount: 1),
        ]
        #expect(CoreMap.levels(coreTypes: [0: "E", 1: "P"], clusters: clusters) == [0: 1, 1: 0])
    }

    @Test func refusesToGuess() {
        // Counts disagree, a letter is unknown, or the device tree gave nothing.
        #expect(CoreMap.levels(coreTypes: [0: "E", 1: "P", 2: "P", 3: "M"], clusters: threeLevels).isEmpty)
        #expect(CoreMap.levels(coreTypes: [0: "E", 1: "E", 2: "P", 3: "X"], clusters: threeLevels).isEmpty)
        #expect(CoreMap.levels(coreTypes: [:], clusters: threeLevels).isEmpty)
    }
}

@Suite struct HostAndMemoryTests {
    @Test func clustersCoverEveryCore() throws {
        #expect(HostReader.read().logicalCoreCount == (try Sysctl.integer("hw.logicalcpu")))
    }

    @Test func missingSysctlThrows() {
        #expect(throws: SystemCallError.self) { try Sysctl.integer("hw.no_such_name") }
        #expect(throws: SystemCallError.self) { try Sysctl.string("hw.no_such_name") }
    }

    @Test func pressureLevelsAreFlags() {
        #expect(MemoryCollector.pressure(level: 1) == .normal)
        #expect(MemoryCollector.pressure(level: 2) == .warning)
        #expect(MemoryCollector.pressure(level: 4) == .critical)
        #expect(MemoryCollector.pressure(level: 3) == nil)
    }

    @Test func liveMemoryIsPlausible() throws {
        let host = HostReader.read()
        let sample = try MemoryCollector.collect(host: host)
        #expect(sample.physicalBytes == host.physicalMemoryBytes)
        #expect(sample.wiredBytes > 0)
        #expect(sample.usedBytes < sample.physicalBytes)
        #expect(sample.swapUsedBytes <= sample.swapTotalBytes)
    }
}
