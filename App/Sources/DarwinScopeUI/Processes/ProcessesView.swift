import Darwin
import DarwinScopeAppCore
import DarwinScopeTelemetry
import SwiftUI

/// Connects table headers to `ProcessQuery`, which owns the ordering rules.
struct ProcessComparator: SortComparator, Hashable {
    var key: ProcessQuery.SortKey
    var order: SortOrder

    func compare(_ lhs: ProcessSample, _ rhs: ProcessSample) -> ComparisonResult {
        guard lhs.identity != rhs.identity else { return .orderedSame }
        let sorted = ProcessQuery(sortKey: key, ascending: order == .forward)
            .apply(to: [lhs, rhs], currentUserID: 0)
        return sorted[0].identity == lhs.identity ? .orderedAscending : .orderedDescending
    }
}

struct ProcessesView: View {
    @Bindable var model: MonitorModel

    @State private var search = ""
    @State private var scope = ProcessQuery.Scope.all
    @State private var sort = [ProcessComparator(key: .cpu, order: .reverse)]
    @State private var showsInspector = true

    var body: some View {
        let all = model.latest?.processes ?? []
        let rows = query.apply(to: all, currentUserID: getuid())
        VStack(spacing: 0) {
            table(rows)
            Divider()
            Text("\(rows.count) of \(all.count) processes. CPU: 100% is one core. macOS restricts figures for other users' processes.")
                .font(.caption).foregroundStyle(Theme.secondaryInk)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 6)
        }
        .searchable(text: $search, prompt: "Name, path or PID")
        .inspector(isPresented: $showsInspector) {
            ProcessInspectorView(model: model)
                .inspectorColumnWidth(min: 280, ideal: 340, max: 460)
        }
        .toolbar {
            ToolbarItemGroup {
                Picker("Show", selection: $scope) {
                    Text("All processes").tag(ProcessQuery.Scope.all)
                    Text("My processes").tag(ProcessQuery.Scope.mine)
                    Text("With figures").tag(ProcessQuery.Scope.measured)
                }
                Button("Inspector", systemImage: "sidebar.right") { showsInspector.toggle() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                    .help("Show or hide the inspector (⌥⌘I)")
            }
        }
    }

    private var query: ProcessQuery {
        let first = sort.first
        return ProcessQuery(
            search: search, scope: scope,
            sortKey: first?.key ?? .cpu, ascending: first?.order == .forward
        )
    }

    private func table(_ rows: [ProcessSample]) -> some View {
        Table(rows, selection: $model.selection, sortOrder: $sort) {
            TableColumn("Name", sortUsing: ProcessComparator(key: .name, order: .forward)) { process in
                HStack(spacing: 5) {
                    Text(process.name).lineLimit(1)
                    if let reason = process.metrics.missingReason {
                        Image(systemName: "lock").foregroundStyle(Theme.secondaryInk)
                            .help(reason).accessibilityLabel(reason)
                    }
                }
            }
            .width(min: 130, ideal: 190)
            TableColumn("PID", sortUsing: ProcessComparator(key: .pid, order: .forward)) {
                number(String($0.identity.pid))
            }
            .width(min: 44, ideal: 54)
            TableColumn("CPU", sortUsing: ProcessComparator(key: .cpu, order: .reverse)) {
                number(Format.percent($0.metrics.value?.cpuUsage))
            }
            .width(min: 54, ideal: 64)
            TableColumn("Memory", sortUsing: ProcessComparator(key: .memory, order: .reverse)) {
                number(Format.bytes($0.metrics.value?.physicalFootprintBytes))
            }
            .width(min: 64, ideal: 78)
            TableColumn("Disk read", sortUsing: ProcessComparator(key: .diskRead, order: .reverse)) {
                number(Format.bytesPerSecond($0.metrics.value?.diskReadBytesPerSecond))
            }
            .width(min: 64, ideal: 82)
            TableColumn("Disk write", sortUsing: ProcessComparator(key: .diskWrite, order: .reverse)) {
                number(Format.bytesPerSecond($0.metrics.value?.diskWriteBytesPerSecond))
            }
            .width(min: 64, ideal: 82)
            TableColumn("Power", sortUsing: ProcessComparator(key: .power, order: .reverse)) {
                number(Format.watts($0.metrics.value?.powerWatts))
            }
            .width(min: 54, ideal: 64)
        }
        .overlay {
            if rows.isEmpty, !search.isEmpty { ContentUnavailableView.search(text: search) }
        }
    }

    private func number(_ text: String) -> some View {
        Text(text).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
    }
}

extension ProcessMetricsResult {
    /// Nil when there are figures.
    var missingReason: String? {
        switch self {
        case .available: nil
        case .restricted: "macOS restricts figures for this process"
        case .exited: "The process exited while it was being read"
        case .failed(let errno): "Could not be read: \(String(cString: strerror(errno)))"
        }
    }
}
