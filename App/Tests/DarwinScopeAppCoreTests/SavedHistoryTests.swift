import DarwinScopeTelemetry
import Foundation
import Testing
@testable import DarwinScopeAppCore

@MainActor @Suite struct SavedHistoryTests {
    private func withFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "darwinscope-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }

    @Test func survivesClosingAndReopening() async throws {
        try await withFolder { folder in
            let all = snapshots(41)
            let end = try #require(all.last).date.addingTimeInterval(1)
            let first = try SavedHistory(folder: folder)
            for snapshot in all { first.record(snapshot) }
            await first.close()
            #expect(first.problem == nil)

            let second = try SavedHistory(folder: folder)
            let cpu = try await second.points(of: .cpuBusy, in: .day, until: end)
            #expect(cpu.map(\.x.timeIntervalSince1970) == [0, 10, 20, 30])
            #expect(cpu.allSatisfy { (0...1).contains($0.y) })
            #expect(Set(cpu.map(\.segment)).count == 1)
            try await second.deleteAll()
            #expect(try await second.points(of: .cpuBusy, in: .day, until: end).isEmpty)
        }
    }

    @Test func neverSavesProcessNames() async throws {
        try await withFolder { folder in
            let saved = try SavedHistory(folder: folder)
            for snapshot in snapshots(30) { saved.record(snapshot) }
            await saved.close()
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            #expect(!files.isEmpty)
            for file in files {
                let data = try Data(contentsOf: file)
                #expect(data.range(of: Data("swift-frontend".utf8)) == nil)
            }
        }
    }

    @Test func missingPeriodsBreakTheLine() async throws {
        try await withFolder { folder in
            let saved = try SavedHistory(folder: folder)
            var all = snapshots(41)
            for index in 21..<41 { all[index].date += 100 }
            for snapshot in all { saved.record(snapshot) }
            await saved.close()
            let end = try #require(all.last).date.addingTimeInterval(1)
            let cpu = try await saved.points(of: .cpuBusy, in: .day, until: end)
            #expect(cpu.map(\.x.timeIntervalSince1970) == [0, 10, 120, 130])
            #expect(cpu.map(\.segment) == [0, 0, 1, 1])
        }
    }
}
