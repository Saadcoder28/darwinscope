/// Traffic of every network interface at one instant.
///
/// macOS has no supported way to read the traffic of single processes without extra rights, so
/// there is none here.
public struct NetworkSample: Sendable, Hashable, Codable {
    public var interfaces: [NetworkInterface]

    public init(interfaces: [NetworkInterface]) { self.interfaces = interfaces }

    /// Bytes per second over all adapters. Leaves out loopback, which never leaves the Mac, and
    /// tunnels and bridges, whose traffic goes through an adapter too. Nil before the second
    /// snapshot. A virtual machine with an adapter of its own can still be counted twice.
    public var receivedBytesPerSecond: Double? { total(\.received) }
    public var sentBytesPerSecond: Double? { total(\.sent) }

    private func total(_ direction: KeyPath<NetworkInterface, NetworkInterface.Traffic>) -> Double? {
        let rates = interfaces.filter { $0.kind == .adapter }.compactMap { $0[keyPath: direction].bytesPerSecond }
        return rates.isEmpty ? nil : rates.reduce(0, +)
    }
}

public struct NetworkInterface: Sendable, Hashable, Codable, Identifiable {
    public enum Kind: String, Sendable, Hashable, Codable, CaseIterable {
        /// Ethernet, Wi-Fi or cellular, including the direct links that AirDrop uses.
        case adapter
        case loopback
        /// Tunnels, such as VPNs, bridges and everything else.
        case virtual
    }

    public struct Traffic: Sendable, Hashable, Codable {
        /// Since the interface was created, usually when the Mac started.
        public var bytes: UInt64
        public var packets: UInt64
        /// Nil when there was no earlier reading, or the interface was created again.
        public var bytesPerSecond: Double?
        public var packetsPerSecond: Double?

        public init(bytes: UInt64, packets: UInt64, bytesPerSecond: Double?, packetsPerSecond: Double?) {
            self.bytes = bytes
            self.packets = packets
            self.bytesPerSecond = bytesPerSecond
            self.packetsPerSecond = packetsPerSecond
        }
    }

    /// Such as en0.
    public var name: String
    public var kind: Kind
    public var received: Traffic
    public var sent: Traffic

    public var id: String { name }

    public init(name: String, kind: Kind, received: Traffic, sent: Traffic) {
        self.name = name
        self.kind = kind
        self.received = received
        self.sent = sent
    }
}
