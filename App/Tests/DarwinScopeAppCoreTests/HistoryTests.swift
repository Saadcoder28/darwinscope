import DarwinScopeTelemetry
import Foundation
import Testing
@testable import DarwinScopeAppCore

@Suite struct HistoryTests {
    @Test func isBounded() {
        var history = TelemetryHistory(systemCapacity: 10, processCapacity: 5)
        let all = snapshots(60)
        for snapshot in all { history.append(snapshot) }
        #expect(history.system.count == 10)
        #expect(history.trackedProcessCount == all.last?.processes.count)
        #expect(history.points(for: all[59].processes[2].identity).count == 5)
    }

    @Test func droppedSnapshotsAndPausesBreakTheLine() {
        var history = TelemetryHistory()
        let all = snapshots(6)
        history.append(all[0])
        history.append(all[1])
        history.append(all[3])
        history.markGap()
        history.append(all[4])
        #expect(history.system.elements.map(\.segment) == [0, 0, 1, 2])
    }

    @Test func sleepBreaksTheLine() {
        // The sequence and the measured interval carry on as if no time had passed.
        var all = snapshots(4)
        for index in 2..<4 { all[index].date += 3600 }
        var history = TelemetryHistory()
        for snapshot in all { history.append(snapshot) }
        #expect(history.system.elements.map(\.segment) == [0, 0, 1, 1])
    }

    @Test func forgetsExitedProcessesUnlessKept() throws {
        let all = snapshots(21)
        let transient = try #require(all[10].started.first)
        var forgetting = TelemetryHistory()
        var keeping = TelemetryHistory()
        for snapshot in all {
            forgetting.append(snapshot)
            keeping.append(snapshot, keeping: transient)
        }
        #expect(forgetting.points(for: transient).isEmpty)
        #expect(keeping.points(for: transient).count == 10)
    }

    @Test func missingReadingsStayMissing() {
        var snapshot = snapshots(2)[1]
        snapshot.cpu = nil
        snapshot.memory = nil
        var history = TelemetryHistory()
        history.append(snapshot)
        #expect(history.system.last?.cpuBusy == nil)
        #expect(history.system.last?.memoryUsedBytes == nil)
    }
}
