import DarwinScopeAppCore
import DarwinScopeTelemetry
import SwiftUI

/// Load of every core, grouped by cluster. The number of clusters varies by chip.
struct CoreLoadView: View {
    let cores: [CoreLoad]
    let clusters: [CoreCluster]

    private struct Group: Identifiable {
        var id: Int
        var name: String
        var cores: [CoreLoad]
    }

    private var groups: [Group] {
        var result = clusters.compactMap { cluster -> Group? in
            let members = cores.filter { $0.clusterLevel == cluster.level }
            return members.isEmpty ? nil : Group(id: cluster.level, name: cluster.name, cores: members)
        }
        let known = Set(clusters.map(\.level))
        let other = cores.filter { core in core.clusterLevel.map { !known.contains($0) } ?? true }
        if !other.isEmpty { result.append(Group(id: -1, name: "Cluster unknown", cores: other)) }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(groups) { group in
                VStack(alignment: .leading, spacing: 6) {
                    Text(group.name).font(.caption.weight(.medium)).foregroundStyle(Theme.secondaryInk)
                    ForEach(group.cores) { core in row(core, cluster: group.name) }
                }
            }
        }
    }

    private func row(_ core: CoreLoad, cluster: String) -> some View {
        HStack(spacing: 8) {
            Text("\(core.index)").frame(width: 18, alignment: .trailing)
                .foregroundStyle(Theme.secondaryInk)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.track)
                    Capsule().fill(Theme.blue)
                        .frame(width: proxy.size.width * min(max(core.load.busy, 0), 1))
                }
            }
            .frame(height: 6)
            Text(Format.percent(core.load.busy, digits: 0)).frame(width: 38, alignment: .trailing)
                .foregroundStyle(Theme.ink)
        }
        .font(.caption.monospacedDigit())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Core \(core.index), \(cluster)")
        .accessibilityValue(Format.percent(core.load.busy, digits: 0))
    }
}
