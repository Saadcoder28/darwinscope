import DarwinScopeTelemetry
import Foundation

/// Invented telemetry for previews, tests and UI work. The app must label it as sample data.
public struct MockTelemetrySource: TelemetrySource {
    public enum Scenario: String, Sendable, CaseIterable {
        case steady, cpuSpikes, memoryPressure
    }

    public let host = HostInfo(
        modelIdentifier: "Mock1,1",
        chipName: "Sample chip",
        osVersion: "0.0",
        physicalMemoryBytes: 16 << 30,
        pageSizeBytes: 16384,
        clusters: [
            CoreCluster(level: 0, name: "Super", logicalCoreCount: 2),
            CoreCluster(level: 1, name: "Performance", logicalCoreCount: 4),
            CoreCluster(level: 2, name: "Efficiency", logicalCoreCount: 4),
        ]
    )

    private let scenario: Scenario
    private let seed: UInt64

    public init(scenario: Scenario = .cpuSpikes, seed: UInt64 = 1) {
        self.scenario = scenario
        self.seed = seed
    }

    public func snapshots(configuration: SamplingConfiguration) -> AsyncStream<TelemetrySnapshot> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: TelemetrySnapshot.self,
            bufferingPolicy: .bufferingNewest(configuration.bufferCapacity)
        )
        var generator = makeGenerator(interval: configuration.interval)
        let task = Task {
            while !Task.isCancelled {
                continuation.yield(generator.next(date: Date()))
                do { try await Task.sleep(for: configuration.interval) } catch { break }
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    public func inspect(_ process: ProcessIdentity) async throws -> ProcessDetail {
        guard let template = MockGenerator.templates.first(where: { $0.pid == process.pid }) else {
            throw ProcessInspectionError.notRunning
        }
        guard !template.restricted else { throw ProcessInspectionError.permissionDenied }
        // Explicit types: Swift 6.3 cannot infer this closure in reasonable time.
        let threads = (0..<template.threads).map { (index: Int) -> ThreadSample in
            let name: String? = if index == 0 {
                "main"
            } else if index.isMultiple(of: 3) {
                nil
            } else {
                "worker-\(index)"
            }
            let step = UInt64(index)
            return ThreadSample(
                id: UInt64(process.pid) * 1000 + step,
                name: name,
                state: index == 1 ? .running : .waiting,
                userTimeNanoseconds: (step + 1) * 730_000_000,
                systemTimeNanoseconds: (step + 1) * 90_000_000,
                priority: index == 0 ? 47 : 31
            )
        }
        return ProcessDetail(identity: process, virtualBytes: 400 << 30, threads: threads)
    }

    func makeGenerator(interval: Duration) -> MockGenerator {
        MockGenerator(host: host, scenario: scenario, seed: seed, interval: interval)
    }
}

/// Produces the same snapshots for the same seed.
struct MockGenerator {
    struct Template {
        var pid: Int32
        var name: String
        var cpu: Double
        var memoryMB: UInt64
        var threads: Int
        var userID: UInt32 = 501
        var restricted = false
    }

    static let templates = [
        Template(pid: 1, name: "launchd", cpu: 0, memoryMB: 0, threads: 4, userID: 0, restricted: true),
        Template(pid: 155, name: "WindowServer", cpu: 0, memoryMB: 0, threads: 22, userID: 88, restricted: true),
        Template(pid: 610, name: "Finder", cpu: 0.02, memoryMB: 180, threads: 9),
        Template(pid: 742, name: "Safari", cpu: 0.35, memoryMB: 620, threads: 31),
        Template(pid: 803, name: "swift-frontend", cpu: 1.6, memoryMB: 940, threads: 8),
        Template(pid: 811, name: "Music", cpu: 0.08, memoryMB: 210, threads: 17),
        Template(pid: 902, name: "Terminal", cpu: 0.03, memoryMB: 95, threads: 7),
        Template(pid: 950, name: "mds_stores", cpu: 0, memoryMB: 0, threads: 5, userID: 0, restricted: true),
    ]
    /// Exists for half of every 20 snapshots, to exercise process launch and exit.
    static let transient = Template(pid: 2000, name: "clang", cpu: 0.9, memoryMB: 310, threads: 3)

    let host: HostInfo
    let scenario: MockTelemetrySource.Scenario
    let intervalNanoseconds: UInt64
    private var random: SplitMix64
    private var sequence: UInt64 = 0
    private var previous: Set<ProcessIdentity> = []

    init(host: HostInfo, scenario: MockTelemetrySource.Scenario, seed: UInt64, interval: Duration) {
        self.host = host
        self.scenario = scenario
        random = SplitMix64(state: seed)
        let parts = interval.components
        intervalNanoseconds = UInt64(max(parts.seconds, 0)) * 1_000_000_000
            + UInt64(max(parts.attoseconds, 0)) / 1_000_000_000
    }

    mutating func next(date: Date) -> TelemetrySnapshot {
        let step = sequence
        sequence += 1
        let isFirst = step == 0
        let spike = scenario == .cpuSpikes && step % 30 >= 24

        var samples = Self.templates.map { sample($0, start: 1_000_000, spike: spike, isFirst: isFirst) }
        if step % 20 >= 10 {
            // A new start time each cycle: the same PID, but a different process.
            samples.append(sample(
                Self.transient, start: 2_000_000 + step / 20, spike: false, isFirst: step % 20 == 10
            ))
        }
        let current = Set(samples.map(\.identity))
        defer { previous = current }

        return TelemetrySnapshot(
            sequence: step,
            date: date,
            uptimeNanoseconds: (step + 1) * intervalNanoseconds,
            intervalNanoseconds: isFirst ? nil : intervalNanoseconds,
            cpu: isFirst ? nil : cpu(spike: spike),
            memory: memory(step: step),
            processes: samples,
            started: isFirst ? [] : Array(current.subtracting(previous)),
            exited: Array(previous.subtracting(current)),
            overhead: CollectionOverhead(
                wallNanoseconds: 2_400_000, cpuNanoseconds: 1_800_000 + random.next() % 400_000
            ),
            issues: [],
            network: network(step: step)
        )
    }

    /// Uses no random numbers, so that the rest of the sample data stays as it was.
    private func network(step: UInt64) -> NetworkSample {
        func traffic(_ mean: Double, phase: Double) -> NetworkInterface.Traffic {
            let rate = mean * (1 + 0.8 * sin(Double(step) / 7 + phase))
            let bytes = mean * Double(step) * Double(intervalNanoseconds) / 1e9
            return .init(
                bytes: 1_000_000 + UInt64(bytes), packets: 1000 + UInt64(bytes / 900),
                bytesPerSecond: step == 0 ? nil : rate, packetsPerSecond: step == 0 ? nil : rate / 900
            )
        }
        let idle = NetworkInterface.Traffic(
            bytes: 0, packets: 0, bytesPerSecond: step == 0 ? nil : 0, packetsPerSecond: step == 0 ? nil : 0
        )
        return NetworkSample(interfaces: [
            NetworkInterface(name: "lo0", kind: .loopback, received: traffic(40_000, phase: 0), sent: traffic(40_000, phase: 0)),
            NetworkInterface(name: "en0", kind: .adapter, received: traffic(1_800_000, phase: 0), sent: traffic(120_000, phase: 2)),
            NetworkInterface(name: "en1", kind: .adapter, received: idle, sent: idle),
            NetworkInterface(name: "utun0", kind: .virtual, received: traffic(9_000, phase: 1), sent: traffic(4_000, phase: 3)),
        ])
    }

    private mutating func sample(
        _ template: Template, start: UInt64, spike: Bool, isFirst: Bool
    ) -> ProcessSample {
        let usage = template.cpu * (spike ? 2.2 : 1) * random.next(in: 0.7...1.3)
        let cpuTime = UInt64(template.cpu * Double(sequence) * Double(intervalNanoseconds))
        return ProcessSample(
            identity: ProcessIdentity(pid: template.pid, startTimeMicroseconds: start),
            parentPID: template.pid == 1 ? 0 : 1,
            userID: template.userID,
            name: template.name,
            executablePath: template.restricted ? nil : "/Applications/\(template.name)",
            metrics: template.restricted ? .restricted : .available(ProcessMetrics(
                cpuUsage: isFirst ? nil : usage,
                diskReadBytesPerSecond: isFirst ? nil : usage * 900_000,
                diskWriteBytesPerSecond: isFirst ? nil : usage * 400_000,
                powerWatts: isFirst ? nil : usage * 1.1,
                cpuTimeNanoseconds: cpuTime,
                physicalFootprintBytes: template.memoryMB << 20,
                residentBytes: (template.memoryMB + 40) << 20,
                diskReadBytes: 50 << 20,
                diskWrittenBytes: 20 << 20,
                instructions: cpuTime * 4,
                cycles: cpuTime * 3
            ))
        )
    }

    private mutating func cpu(spike: Bool) -> CPUSample {
        var cores: [CoreLoad] = []
        for cluster in host.clusters {
            for _ in 0..<cluster.logicalCoreCount {
                let base = cluster.level < 2 ? (spike ? 0.9 : 0.3) : 0.2
                let busy = min(base * random.next(in: 0.6...1.4), 1)
                cores.append(CoreLoad(
                    index: cores.count,
                    clusterLevel: cluster.level,
                    load: CPULoad(user: busy * 0.7, system: busy * 0.3, nice: 0, idle: 1 - busy)
                ))
            }
        }
        let count = Double(cores.count)
        return CPUSample(
            total: CPULoad(
                user: cores.reduce(0) { $0 + $1.load.user } / count,
                system: cores.reduce(0) { $0 + $1.load.system } / count,
                nice: 0,
                idle: cores.reduce(0) { $0 + $1.load.idle } / count
            ),
            cores: cores
        )
    }

    private func memory(step: UInt64) -> MemorySample {
        let total = host.physicalMemoryBytes
        // Climbs from 40% to 90% of memory over 100 snapshots, then stays there.
        let used = scenario == .memoryPressure ? 0.4 + 0.5 * min(Double(step) / 100, 1) : 0.55
        let share = { (fraction: Double) in UInt64(Double(total) * fraction) }
        return MemorySample(
            physicalBytes: total,
            freeBytes: share(0.95 - used),
            activeBytes: share(used * 0.5),
            inactiveBytes: share(used * 0.2),
            wiredBytes: share(used * 0.2),
            compressorBytes: share(used * 0.1),
            anonymousBytes: share(used * 0.7),
            purgeableBytes: 0,
            fileBackedBytes: share(0.05),
            swapUsedBytes: used > 0.75 ? 1 << 30 : 0,
            swapTotalBytes: 2 << 30,
            pressure: used > 0.85 ? .critical : (used > 0.7 ? .warning : .normal)
        )
    }
}

/// Small seedable generator. The system one cannot be seeded.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func next(in range: ClosedRange<Double>) -> Double {
        Double.random(in: range, using: &self)
    }
}
