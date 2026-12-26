import Darwin
import DarwinScopeTelemetry

/// Reads the traffic counters of all network interfaces and turns them into rates.
struct NetworkCollector {
    struct Counters: Equatable {
        var name: String
        var type: Int32
        var receivedBytes: UInt64, receivedPackets: UInt64, sentBytes: UInt64, sentPackets: UInt64
    }

    private var previous: [String: Counters] = [:]
    private var previousUptime: UInt64?

    mutating func collect() throws -> NetworkSample {
        let counters = try Self.read()
        return sample(counters, at: Clock.uptimeNanoseconds())
    }

    mutating func sample(_ counters: [Counters], at uptime: UInt64) -> NetworkSample {
        let seconds = previousUptime.map { Double(uptime - $0) / 1e9 } ?? 0
        let interfaces = counters.map { now in
            let before = previous[now.name]
            // A counter that went back belongs to a new interface with an old name.
            let isSame = before.map {
                now.receivedBytes >= $0.receivedBytes && now.receivedPackets >= $0.receivedPackets
                    && now.sentBytes >= $0.sentBytes && now.sentPackets >= $0.sentPackets
            } ?? false
            func traffic(_ bytes: KeyPath<Counters, UInt64>, _ packets: KeyPath<Counters, UInt64>) -> NetworkInterface.Traffic {
                func rate(_ counter: KeyPath<Counters, UInt64>) -> Double? {
                    guard let before, isSame, seconds > 0 else { return nil }
                    return Double(now[keyPath: counter] - before[keyPath: counter]) / seconds
                }
                return .init(
                    bytes: now[keyPath: bytes], packets: now[keyPath: packets], bytesPerSecond: rate(bytes), packetsPerSecond: rate(packets)
                )
            }
            return NetworkInterface(
                name: now.name, kind: Self.kind(type: now.type),
                received: traffic(\.receivedBytes, \.receivedPackets), sent: traffic(\.sentBytes, \.sentPackets)
            )
        }
        previous = Dictionary(counters.map { ($0.name, $0) }) { first, _ in first }
        previousUptime = uptime
        return NetworkSample(interfaces: interfaces)
    }

    static func kind(type: Int32) -> NetworkInterface.Kind {
        switch type {
        case IFT_ETHER, IFT_CELLULAR: .adapter
        case IFT_LOOP: .loopback
        default: .virtual
        }
    }

    /// The interface MIB, because it counts exactly and in 64 bits. The routing sysctls, which most
    /// examples use, round to 1 KiB for other vendors' programs and start again at 4 GiB.
    static func read() throws -> [Counters] {
        var name = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFALLDATA, 0, IFDATA_GENERAL]
        // An interface can appear between asking for the size and reading.
        for _ in 0..<3 {
            var size = 0
            guard sysctl(&name, UInt32(name.count), nil, &size, nil, 0) == 0 else { throw error() }
            var entries = [ifmibdata](repeating: ifmibdata(), count: size / MemoryLayout<ifmibdata>.stride + 4)
            size = entries.count * MemoryLayout<ifmibdata>.stride
            if sysctl(&name, UInt32(name.count), &entries, &size, nil, 0) == 0 {
                return entries.prefix(size / MemoryLayout<ifmibdata>.stride).map { entry in
                    Counters(
                        name: withUnsafeBytes(of: entry.ifmd_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) },
                        type: Int32(entry.ifmd_data.ifi_type),
                        receivedBytes: entry.ifmd_data.ifi_ibytes, receivedPackets: entry.ifmd_data.ifi_ipackets,
                        sentBytes: entry.ifmd_data.ifi_obytes, sentPackets: entry.ifmd_data.ifi_opackets
                    )
                }
            }
            guard errno == ENOMEM else { throw error() }
        }
        throw error()
    }

    private static func error() -> SystemCallError { SystemCallError(call: "sysctl net.link.generic", code: .errno(errno)) }
}
