import DarwinScopeTelemetry
import Foundation
import Testing
@testable import DarwinScopeAppCore

@Suite struct ProcessQueryTests {
    private let processes = snapshots(2)[1].processes

    private func names(_ query: ProcessQuery) -> [String] {
        query.apply(to: processes, currentUserID: 501).map(\.name)
    }

    @Test(arguments: [true, false]) func unmeasuredProcessesSortLast(ascending: Bool) {
        let result = ProcessQuery(sortKey: .memory, ascending: ascending)
            .apply(to: processes, currentUserID: 501)
        let measured = result.prefix { $0.metrics.value != nil }
        #expect(measured.count == 5)
        #expect(result.dropFirst(5).allSatisfy { $0.metrics.value == nil })
        let sizes = measured.compactMap { $0.metrics.value?.physicalFootprintBytes }
        #expect(sizes == (ascending ? sizes.sorted() : sizes.sorted(by: >)))
    }

    @Test func searchMatchesNamePathOrWholePID() {
        #expect(names(ProcessQuery(search: " safari ")) == ["Safari"])
        #expect(names(ProcessQuery(search: "742")) == ["Safari"])
        #expect(names(ProcessQuery(search: "74")).isEmpty)
        #expect(names(ProcessQuery(search: "/applications/", sortKey: .pid, ascending: true)).count == 5)
    }

    @Test func scopes() {
        #expect(names(ProcessQuery(scope: .all)).count == 8)
        #expect(names(ProcessQuery(scope: .measured)).count == 5)
        #expect(ProcessQuery(scope: .mine).apply(to: processes, currentUserID: 0).count == 2)
    }
}
