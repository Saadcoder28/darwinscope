import DarwinScopeAppCore
import DarwinScopeTelemetry
import SwiftUI

struct DashboardView: View {
    let model: MonitorModel

    /// The dashboard shows recent activity; the full history has its own view.
    static let window: TimeInterval = 300

    var body: some View {
        let points = recentPoints
        ScrollView {
            VStack(spacing: 14) {
                tiles(points.last)
                HStack(alignment: .top, spacing: 14) {
                    cpuCard(points)
                    memoryCard(points)
                }
                HStack(alignment: .top, spacing: 14) {
                    trafficCard("Network received", points) { $0.receivedBytesPerSecond }
                    trafficCard("Network sent", points) { $0.sentBytesPerSecond }
                }
                HStack(alignment: .top, spacing: 14) {
                    VStack(spacing: 14) {
                        Card(title: "Cores", subtitle: "Share of time busy") {
                            if let cpu = model.latest?.cpu {
                                CoreLoadView(cores: cpu.cores, clusters: model.host.clusters)
                            } else {
                                Text("Waiting for a second reading").foregroundStyle(Theme.secondaryInk)
                            }
                        }
                        Card(title: "Network interfaces", subtitle: "Received and sent now, largest totals first") {
                            NetworkInterfacesView(network: model.latest?.network)
                        }
                    }
                    VStack(spacing: 14) {
                        Card(title: "Memory in use") {
                            if let memory = model.latest?.memory {
                                MemoryBreakdownView(memory: memory)
                            } else {
                                Text("Not available").foregroundStyle(Theme.secondaryInk)
                            }
                        }
                        Card(title: "Busiest processes", subtitle: "100% is one core") {
                            BusiestProcessesView(processes: model.latest?.processes ?? [])
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(Theme.page)
    }

    private var recentPoints: [SystemPoint] {
        let all = model.history.system.elements
        guard let last = all.last else { return [] }
        let start = last.date.addingTimeInterval(-Self.window)
        return Array(all.drop { $0.date < start })
    }

    private func tiles(_ point: SystemPoint?) -> some View {
        let memory = model.latest?.memory
        let processes = model.latest?.processes ?? []
        let restricted = processes.count { $0.metrics == .restricted }
        return HStack(spacing: 14) {
            StatTile(label: "CPU", value: Format.percent(point?.cpuBusy), note: "of all cores")
            StatTile(
                label: "Memory used", value: Format.bytes(memory?.usedBytes),
                note: "of \(Format.bytes(model.host.physicalMemoryBytes))"
            )
            StatTile(
                label: "Memory pressure", value: memory?.pressure?.label ?? Format.unavailable,
                note: memory.map { "\(Format.bytes($0.swapUsedBytes)) swap used" },
                symbol: memory?.pressure?.symbol,
                symbolColor: memory?.pressure?.color ?? Theme.secondaryInk
            )
            StatTile(
                label: "Processes", value: model.latest.map { "\($0.processes.count)" } ?? Format.unavailable,
                note: model.latest.map { _ in "\(restricted) restricted by macOS" }
            )
            StatTile(
                label: "Profiler overhead", value: Format.percent(point?.overheadFraction, digits: 2),
                note: "of one core, collection only"
            )
        }
    }

    private func cpuCard(_ points: [SystemPoint]) -> some View {
        Card(title: "CPU", subtitle: "Share of all cores, last 5 minutes") {
            TimeSeriesChart(
                name: "CPU",
                points: [TimePoint](points, value: { $0.cpuBusy }),
                yDomain: 0...1,
                format: { Format.percent($0, digits: 0) },
                detail: { id in
                    guard let first = points.first?.id, points.indices.contains(id - first) else { return nil }
                    let point = points[id - first]
                    return "User \(Format.percent(point.cpuUser)), system \(Format.percent(point.cpuSystem))"
                }
            )
            .frame(height: 180)
        }
    }

    private func trafficCard(
        _ name: String, _ points: [SystemPoint], value: @escaping (SystemPoint) -> Double?
    ) -> some View {
        let series = [TimePoint](points, value: value)
        return Card(title: name, subtitle: "All adapters, without VPN tunnels, last 5 minutes") {
            TimeSeriesChart(
                name: name, points: series,
                yDomain: AxisScale.traffic(upTo: series.map(\.y).max() ?? 0),
                format: { Format.bytesPerSecond($0) },
                drawnPoints: 100
            )
            .frame(height: 130)
        }
    }

    private func memoryCard(_ points: [SystemPoint]) -> some View {
        Card(title: "Memory used", subtitle: "App, wired and compressor, last 5 minutes") {
            TimeSeriesChart(
                name: "Memory used",
                points: [TimePoint](points, bytes: { $0.memoryUsedBytes }),
                yDomain: 0...Double(max(model.host.physicalMemoryBytes, 1)),
                format: { Format.bytes(UInt64(max($0, 0))) }
            )
            .frame(height: 180)
        }
    }
}

/// The interfaces that have carried anything. A Mac has many that never do.
struct NetworkInterfacesView: View {
    let network: NetworkSample?

    /// By total and not by rate, so that the rows keep their places.
    static func rows(_ network: NetworkSample) -> [NetworkInterface] {
        let used = network.interfaces.filter { $0.received.bytes > 0 || $0.sent.bytes > 0 }
        return Array(used.sorted {
            let (a, b) = (Double($0.received.bytes) + Double($0.sent.bytes), Double($1.received.bytes) + Double($1.sent.bytes))
            return a == b ? $0.name < $1.name : a > b
        }.prefix(6))
    }

    var body: some View {
        if let network {
            VStack(spacing: 6) {
                ForEach(Self.rows(network)) { interface in
                    HStack(spacing: 8) {
                        Text(interface.name).foregroundStyle(Theme.ink)
                        Text(interface.kind.label).foregroundStyle(Theme.secondaryInk)
                        Spacer()
                        rate("arrow.down", interface.received)
                        rate("arrow.up", interface.sent)
                    }
                    .lineLimit(1)
                    .font(.callout)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(interface.name), \(interface.kind.label)")
                    .accessibilityValue("Received \(Format.bytesPerSecond(interface.received.bytesPerSecond)), sent \(Format.bytesPerSecond(interface.sent.bytesPerSecond))")
                }
            }
        } else {
            Text("Not available").foregroundStyle(Theme.secondaryInk)
        }
    }

    private func rate(_ symbol: String, _ traffic: NetworkInterface.Traffic) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.caption).foregroundStyle(Theme.secondaryInk)
            Spacer(minLength: 0)
            Text(Format.bytesPerSecond(traffic.bytesPerSecond)).monospacedDigit().foregroundStyle(Theme.ink)
        }
        .frame(width: 92)
    }
}

extension NetworkInterface.Kind {
    var label: String {
        switch self {
        case .adapter: "Adapter"
        case .loopback: "Loopback"
        case .virtual: "Virtual"
        }
    }
}

struct BusiestProcessesView: View {
    let processes: [ProcessSample]

    var body: some View {
        let top = ProcessQuery(scope: .measured).apply(to: processes, currentUserID: 0)
            .filter { $0.metrics.value?.cpuUsage != nil }
            .prefix(5)
        VStack(spacing: 6) {
            ForEach(top) { process in
                HStack {
                    Text(process.name).lineLimit(1).foregroundStyle(Theme.ink)
                    Spacer()
                    Text(Format.percent(process.metrics.value?.cpuUsage)).monospacedDigit()
                        .foregroundStyle(Theme.ink)
                }
                .font(.callout)
                .accessibilityElement(children: .combine)
            }
            if top.isEmpty {
                Text("Waiting for a second reading").foregroundStyle(Theme.secondaryInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
