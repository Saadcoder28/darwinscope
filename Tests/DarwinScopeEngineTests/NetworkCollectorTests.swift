import Darwin
import DarwinScopeTelemetry
import Foundation
import Testing
@testable import DarwinScopeEngine

@Suite struct NetworkCollectorTests {
    private func counters(_ name: String, _ received: UInt64, _ sent: UInt64, _ type: Int32 = IFT_ETHER) -> NetworkCollector.Counters {
        .init(name: name, type: type, receivedBytes: received, receivedPackets: received / 100, sentBytes: sent, sentPackets: sent / 100)
    }

    @Test func ratesUseMeasuredTime() {
        var collector = NetworkCollector()
        let first = collector.sample([counters("en0", 1_000, 5_000)], at: 1_000_000_000)
        #expect(first.interfaces[0].received == .init(bytes: 1_000, packets: 10, bytesPerSecond: nil, packetsPerSecond: nil))
        #expect(first.receivedBytesPerSecond == nil)
        let second = collector.sample([counters("en0", 2_000, 5_000)], at: 1_500_000_000)
        #expect(second.interfaces[0].received == .init(bytes: 2_000, packets: 20, bytesPerSecond: 2_000, packetsPerSecond: 20))
        #expect(second.interfaces[0].sent.bytesPerSecond == 0)
    }

    @Test func totalLeavesOutTrafficThatIsNotOnAnAdapter() {
        var collector = NetworkCollector()
        func all(_ n: UInt64) -> [NetworkCollector.Counters] {
            [counters("lo0", 500 * n, 500 * n, IFT_LOOP), counters("en0", 300 * n, 100 * n), counters("en1", 100 * n, 0),
             counters("utun0", 300 * n, 100 * n, IFT_OTHER), counters("bridge0", 100 * n, 0, IFT_BRIDGE)]
        }
        _ = collector.sample(all(1), at: 1_000_000_000)
        let sample = collector.sample(all(2), at: 2_000_000_000)
        #expect(sample.interfaces.map(\.kind) == [.loopback, .adapter, .adapter, .virtual, .virtual])
        #expect(sample.receivedBytesPerSecond == 400)
        #expect(sample.sentBytesPerSecond == 100)
    }

    @Test func newAndReplacedInterfacesHaveNoRate() {
        var collector = NetworkCollector()
        _ = collector.sample([counters("en0", 1_000, 1_000), counters("en5", 9_000, 0)], at: 1_000_000_000)
        let sample = collector.sample([counters("en0", 3_000, 1_000), counters("en5", 100, 200), counters("en6", 700, 0)], at: 2_000_000_000)
        #expect(sample.interfaces.map(\.received.bytesPerSecond) == [2_000, nil, nil])
        #expect(sample.interfaces[1].sent.bytesPerSecond == nil)
        #expect(sample.receivedBytesPerSecond == 2_000)
    }

    @Test func countsLoopbackTrafficOfItsOwn() throws {
        let descriptors = (socket(AF_INET, SOCK_DGRAM, 0), socket(AF_INET, SOCK_DGRAM, 0))
        defer { close(descriptors.0); close(descriptors.1) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let connected = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptors.0, $0, length) == 0 && getsockname(descriptors.0, $0, &length) == 0 && connect(descriptors.1, $0, length) == 0
            }
        }
        try #require(connected)
        func loopback() throws -> NetworkCollector.Counters { try #require(try NetworkCollector.read().first { $0.type == IFT_LOOP }) }
        let before = try loopback(), data = [UInt8](repeating: 0, count: 1_000)
        for _ in 0..<50 { #expect(send(descriptors.1, data, data.count, 0) == data.count) }
        let after = try loopback()
        // At least, because other programs use the loopback interface too.
        #expect(after.sentBytes - before.sentBytes >= 50_000)
        #expect(after.sentPackets - before.sentPackets >= 50)
    }

    @Test func snapshotsHaveNetworkTraffic() throws {
        var sampler = Sampler(host: HostReader.read())
        #expect(sampler.collect().network?.interfaces.contains { $0.kind == .loopback } == true)
        usleep(20_000)
        let second = sampler.collect()
        #expect(second.network?.interfaces.first { $0.kind == .loopback }?.received.bytesPerSecond != nil)
        #expect(!second.issues.contains { $0.subsystem == .network })
        #expect(try JSONDecoder().decode(TelemetrySnapshot.self, from: JSONEncoder().encode(second)) == second)
    }
}
