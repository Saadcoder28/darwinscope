import DarwinScopeTelemetry
import Foundation
import Testing
@testable import DarwinScopeDiagnostics

/// Feeds a detector invented snapshots, one interval apart.
private struct Session {
    var detector: BottleneckDetector
    var interval = 1.0
    var seconds = 0.0
    var sequence: UInt64 = 0
    var findings: [Finding] = []

    init(_ rules: DetectionRules = DetectionRules(), interval: Double = 1) {
        detector = BottleneckDetector(rules: rules)
        self.interval = interval
    }

    static let start = Date(timeIntervalSince1970: 1_000_000)

    mutating func add(
        busy: Double? = 0, pressure: MemoryPressure? = .normal, swap: Double = 0,
        _ processes: [ProcessSample] = [], issues: [CollectionIssue] = []
    ) {
        seconds += interval
        findings = detector.add(TelemetrySnapshot(
            sequence: sequence, date: Self.start.addingTimeInterval(seconds),
            uptimeNanoseconds: UInt64(seconds * 1e9),
            intervalNanoseconds: sequence == 0 ? nil : UInt64(interval * 1e9),
            cpu: busy.map { CPUSample(total: CPULoad(user: $0, system: 0, nice: 0, idle: 1 - $0), cores: []) },
            memory: MemorySample(
                physicalBytes: 16 << 30, freeBytes: 0, activeBytes: 0, inactiveBytes: 0, wiredBytes: 0,
                compressorBytes: 0, anonymousBytes: 0, purgeableBytes: 0, fileBackedBytes: 0,
                swapUsedBytes: UInt64(swap), swapTotalBytes: 0, pressure: pressure
            ),
            processes: processes, started: [], exited: [],
            overhead: CollectionOverhead(wallNanoseconds: 0, cpuNanoseconds: 0), issues: issues
        ))
        sequence += 1
    }

    mutating func run(_ duration: Double, _ step: (inout Session, Double) -> Void) {
        for i in 0..<Int((duration / interval).rounded()) { step(&self, Double(i) * interval) }
    }
}

private func process(
    _ pid: Int32 = 1, started: UInt64 = 1, cpu: Double? = 0, disk: Double = 0, footprint: Double = 50e6
) -> ProcessSample {
    ProcessSample(
        identity: ProcessIdentity(pid: pid, startTimeMicroseconds: started), parentPID: 0, userID: 0,
        name: "test-\(pid)", executablePath: nil,
        metrics: .available(ProcessMetrics(
            cpuUsage: cpu, diskReadBytesPerSecond: disk / 2, diskWriteBytesPerSecond: disk / 2, powerWatts: nil,
            cpuTimeNanoseconds: 0, physicalFootprintBytes: UInt64(footprint), residentBytes: 0,
            diskReadBytes: 0, diskWrittenBytes: 0, instructions: 0, cycles: 0
        ))
    )
}

@Suite struct BottleneckDetectorTests {
    @Test(arguments: [0.1, 1, 10])
    func followsAnEpisodeFromStartToEnd(interval: Double) throws {
        var session = Session(interval: interval)
        session.run(20) { s, _ in s.add(busy: 0.2) }
        session.run(20) { s, _ in s.add(busy: 1) }
        #expect(session.findings == [])
        session.run(40) { s, _ in s.add(busy: 1) }
        let finding = try #require(session.findings.first)
        #expect(session.findings.count == 1)
        #expect(finding.kind == .cpuSaturation && finding.severity == .notice)
        #expect(finding.end == nil && finding.process == nil)
        // Averaging delays the start by the time the average needs to climb.
        let start = finding.start.timeIntervalSince(Session.start)
        #expect(start >= 20 && start <= 20 + 12 + interval)
        let evidence = try #require(finding.evidence.first)
        #expect(evidence.metric == .systemCPU && evidence.unit == .fraction && evidence.threshold == 0.9)
        #expect(evidence.observed > 0.9 && evidence.peak >= evidence.observed)
        #expect(abs(evidence.seconds - (session.seconds - start)) < 0.01)

        session.run(300) { s, _ in s.add(busy: 1) }
        #expect(session.findings.map(\.severity) == [.warning])
        #expect(session.findings.map(\.id) == [finding.id])

        let stopped = session.seconds
        session.run(60) { s, _ in s.add(busy: 0.1) }
        let ended = try #require(session.findings.first)
        #expect(session.findings.count == 1 && ended.id == finding.id && ended.severity == .warning)
        let end = try #require(ended.end).timeIntervalSince(Session.start)
        #expect(end >= stopped - 0.01 && end <= stopped + 3)
    }

    @Test func ignoresShortBursts() {
        var session = Session()
        session.run(600) { s, t in s.add(busy: t.truncatingRemainder(dividingBy: 40) < 20 ? 1 : 0.1) }
        #expect(session.findings == [])
    }

    @Test func aShortDipOrAMissingValueEndsNothing() {
        var session = Session()
        session.run(200) { s, t in
            s.add(busy: t == 100 ? 0.3 : (120..<150).contains(t) ? nil : 1)
        }
        #expect(session.findings.count == 1)
        #expect(session.findings.first?.end == nil)
        // The 30 seconds without a value do not count.
        #expect((session.findings.first?.evidence.first?.seconds ?? 0) < 171)
    }

    @Test func aValueNearItsThresholdIsOneEpisode() {
        var session = Session()
        session.run(1200) { s, t in s.add(busy: t.truncatingRemainder(dividingBy: 60) < 40 ? 0.95 : 0.8) }
        #expect(session.findings.count == 1)
    }

    @Test func droppedSnapshotsCountForNothing() {
        var session = Session()
        session.add()
        session.run(20) { s, _ in s.add(busy: 1) }
        session.seconds += 100
        session.add(busy: 1)
        #expect(session.findings == [])
    }

    /// The app keeps its detector when the user pauses or changes the interval: the sequence starts
    /// again and the first snapshot has no interval, but uptime goes on.
    @Test(arguments: [5.0, 50]) func aShortPauseChangesNothing(pause: Double) throws {
        func grow(_ s: inout Session) {
            s.add(busy: s.sequence == 0 ? nil : 1, [process(cpu: s.sequence == 0 ? nil : 0, footprint: 50e6 + s.seconds * 1e6)])
        }
        var session = Session()
        session.run(600) { s, _ in grow(&s) }
        let id = try #require(session.findings.first).id
        #expect(session.findings.map(\.kind) == [.cpuSaturation])
        session.seconds += pause
        session.sequence = 0
        session.interval = 2
        session.run(180) { s, _ in grow(&s) }
        #expect(Set(session.findings.map(\.kind)) == [.cpuSaturation, .memoryGrowth])
        let cpu = try #require(session.findings.first { $0.id == id })
        // The pause does not count, nor the first snapshots of the two sessions.
        #expect(cpu.end == nil && abs((cpu.evidence.first?.seconds ?? 0) - 777) < 0.01)
    }

    @Test func aLongPauseEndsEverythingWhenItBegan() throws {
        var session = Session()
        session.run(200) { s, _ in s.add(busy: 1) }
        let paused = Session.start.addingTimeInterval(session.seconds)
        session.seconds += 3600
        session.sequence = 0
        session.run(20) { s, _ in s.add(busy: 1) }
        #expect(session.findings.map(\.end) == [paused])
        session.run(20) { s, _ in s.add(busy: 1) }
        #expect(session.findings.map { $0.end == nil } == [true, false])
        #expect(Set(session.findings.map(\.id)).count == 2)
    }

    @Test func memoryPressureFollowsTheKernel() throws {
        var session = Session()
        session.add()
        session.run(4) { s, _ in s.add(pressure: .warning) }
        #expect(session.findings == [])
        session.run(4) { s, _ in s.add(pressure: .warning) }
        #expect(session.findings.map(\.severity) == [.warning])
        session.run(2) { s, _ in s.add(pressure: .critical) }
        #expect(session.findings.map(\.severity) == [.critical])
        session.run(5) { s, _ in s.add(pressure: .warning) }
        let finding = try #require(session.findings.first)
        #expect(finding.severity == .critical && finding.end == nil)
        #expect(finding.evidence.first?.observed == 1 && finding.evidence.first?.peak == 2)
        session.run(20) { s, _ in s.add(pressure: nil) }
        #expect(session.findings.first?.end == nil)
        session.run(20) { s, _ in s.add() }
        #expect(session.findings.count == 1 && session.findings.first?.end != nil)
    }

    @Test func namesTheProcess() throws {
        var session = Session()
        session.run(200) { s, _ in s.add([process(1, cpu: 1.5), process(2, cpu: 0.5), process(3, cpu: nil)]) }
        let finding = try #require(session.findings.first)
        #expect(session.findings.count == 1)
        #expect(finding.kind == .highProcessCPU && finding.process?.pid == 1 && finding.processName == "test-1")
        #expect(finding.evidence.first?.unit == .cores && finding.evidence.first?.observed == 1.5)
    }

    @Test func anExitEndsTheEpisodeAndAReusedPIDStartsAnother() throws {
        var session = Session()
        session.run(200) { s, _ in s.add([process(1, cpu: 1)]) }
        session.add([process(1, started: 2, cpu: 1)])
        #expect(session.findings.count == 1)
        #expect(session.findings.first?.end == Session.start.addingTimeInterval(session.seconds))
        session.run(200) { s, _ in s.add([process(1, started: 2, cpu: 1)]) }
        #expect(session.findings.map { $0.end == nil } == [true, false])
        #expect(Set(session.findings.map(\.id)).count == 2)
    }

    @Test func aFailedProcessListEndsNothing() {
        var session = Session()
        session.run(200) { s, _ in s.add([process(cpu: 1)]) }
        session.add([], issues: [CollectionIssue(subsystem: .processes, message: "test")])
        #expect(session.findings.count == 1 && session.findings.first?.end == nil)
    }

    @Test func reportsHeavyDiskUse() {
        var session = Session()
        session.run(50) { s, _ in s.add([process(disk: 400e6)]) }
        #expect(session.findings == [])
        session.run(50) { s, _ in s.add([process(disk: 400e6)]) }
        #expect(session.findings.map(\.kind) == [.heavyDiskIO])
    }

    @Test(arguments: [1.0, 60]) func reportsSteadyGrowthOfMemory(interval: Double) throws {
        var session = Session(interval: interval)
        // 20 MB a minute, on top of memory that is taken and given back.
        session.run(900) { s, t in
            s.add([process(footprint: 50e6 + t / 60 * 20e6 + (Int(t) % 3 == 0 ? 80e6 : 0))])
        }
        let finding = try #require(session.findings.first)
        #expect(session.findings.count == 1 && finding.kind == .memoryGrowth)
        let evidence = try #require(finding.evidence.first)
        #expect(evidence.metric == .footprintGrowth && abs(evidence.observed - 200e6) < 25e6)
        session.run(900) { s, _ in s.add([process(footprint: 400e6)]) }
        #expect(session.findings.first?.end != nil)
    }

    @Test func otherChangesOfMemoryAreNotGrowth() {
        var session = Session()
        session.run(3600) { s, t in
            s.add([
                process(1, footprint: t < 1000 ? 50e6 : 900e6),                     // one large allocation
                process(2, footprint: 50e6 + t.truncatingRemainder(dividingBy: 50) * 20e6), // sawtooth
                process(3, footprint: 4e9 + t / 60 * 20e6),                         // small next to what it had
            ])
        }
        #expect(session.findings == [])
    }

    @Test func reportsGrowthOfSwap() {
        var session = Session(interval: 10)
        session.run(1200) { s, t in s.add(swap: t < 700 ? 2e9 : 3.5e9) }
        #expect(session.findings.map(\.kind) == [.swapGrowth])
        #expect(session.findings.first?.severity == .warning)
    }

    @Test func keepsALimitedNumberOfEndedFindings() {
        var rules = DetectionRules()
        rules.endedLimit = 3
        rules.processCPU.noticeAfter = 1
        var session = Session(rules)
        for start in 1...10 as ClosedRange<UInt64> {
            session.run(5) { s, _ in s.add([process(started: start, cpu: 1)]) }
        }
        #expect(session.findings.count == 4)
        #expect(session.findings.dropFirst().map { $0.process?.startTimeMicroseconds } == [9, 8, 7])
    }

    @Test func findingsSurviveJSON() throws {
        var session = Session()
        session.run(200) { s, _ in s.add([process(cpu: 1)]) }
        #expect(!session.findings.isEmpty)
        let decoded = try JSONDecoder().decode([Finding].self, from: JSONEncoder().encode(session.findings))
        #expect(decoded == session.findings)
    }
}
