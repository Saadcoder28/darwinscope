import DarwinScopeAppCore
import SwiftUI

/// This session's readings, as charts or as a table, and the averages saved on disk.
struct HistoryView: View {
    enum Range: Double, CaseIterable, Identifiable {
        case fiveMinutes = 300, fifteenMinutes = 900, hour = 3600, all = 0

        var id: Self { self }
        var label: String {
            switch self {
            case .fiveMinutes: "5 minutes"
            case .fifteenMinutes: "15 minutes"
            case .hour: "1 hour"
            case .all: "Everything kept"
            }
        }
    }

    enum Presentation: String, CaseIterable, Identifiable {
        case charts = "Charts", table = "Table"
        var id: Self { self }
    }

    let model: MonitorModel
    @State private var range: Range
    /// Set while saved history is shown in place of this session.
    @State private var savedRange: SavedRange?
    @State private var presentation: Presentation

    init(model: MonitorModel, range: Range = .all, presentation: Presentation = .charts) {
        self.model = model
        _range = State(initialValue: range)
        _presentation = State(initialValue: presentation)
    }

    var body: some View {
        let points = selectedPoints
        VStack(spacing: 0) {
            HStack {
                if model.savedHistory != nil {
                    Picker("History", selection: $savedRange) {
                        Text("This session").tag(SavedRange?.none)
                        Text("Last 24 hours").tag(SavedRange?.some(.day))
                        Text("Last 7 days").tag(SavedRange?.some(.week))
                        Text("Last 30 days").tag(SavedRange?.some(.month))
                    }
                    .fixedSize()
                }
                Picker("Range", selection: $range) {
                    ForEach(Range.allCases) { Text($0.label).tag($0) }
                }
                .fixedSize().disabled(savedRange != nil)
                Spacer()
                Picker("Show as", selection: $presentation) {
                    ForEach(Presentation.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().disabled(savedRange != nil)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            if let savedRange, let saved = model.savedHistory {
                SavedHistoryView(saved: saved, range: savedRange, host: model.host)
            } else {
                switch presentation {
                case .charts: charts(points)
                case .table: table(points)
                }
                Divider()
                Text("\(points.count) readings. DarwinScope keeps the latest \(model.history.system.capacity) in memory and discards them when it quits.")
                    .font(.caption).foregroundStyle(Theme.secondaryInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 6)
            }
        }
        .background(Theme.page)
    }

    private var selectedPoints: [SystemPoint] {
        let all = model.history.system.elements
        guard range != .all, let last = all.last else { return all }
        let start = last.date.addingTimeInterval(-range.rawValue)
        return Array(all.drop { $0.date < start })
    }

    private func charts(_ points: [SystemPoint]) -> some View {
        let swap = [TimePoint](points, bytes: { $0.swapUsedBytes })
        let overhead = [TimePoint](points, value: { $0.overheadFraction })
        return ScrollView {
            VStack(spacing: 14) {
                card("CPU", "Share of all cores", [TimePoint](points, value: { $0.cpuBusy }), 0...1) {
                    Format.percent($0, digits: 0)
                }
                card(
                    "Memory used", "App, wired and compressor",
                    [TimePoint](points, bytes: { $0.memoryUsedBytes }),
                    0...Double(max(model.host.physicalMemoryBytes, 1))
                ) { Format.bytes(UInt64(max($0, 0))) }
                card("Swap used", nil, swap, AxisScale.bytes(upTo: swap.map(\.y).max() ?? 0)) {
                    Format.bytes(UInt64(max($0, 0)))
                }
                card(
                    "Profiler overhead", "CPU time spent collecting, as a share of one core",
                    overhead, AxisScale.overhead(upTo: overhead.map(\.y).max() ?? 0)
                ) { Format.percent($0, digits: 2) }
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
        }
    }

    private func card(
        _ title: String, _ subtitle: String?, _ points: [TimePoint],
        _ domain: ClosedRange<Double>, format: @escaping (Double) -> String
    ) -> some View {
        Card(title: title, subtitle: subtitle) {
            TimeSeriesChart(name: title, points: points, yDomain: domain, format: format)
                .frame(height: 130)
        }
    }

    private func table(_ points: [SystemPoint]) -> some View {
        Table(Array(points.reversed())) {
            TableColumn("Time") { Text($0.date, format: .dateTime.hour().minute().second()).monospacedDigit() }
            TableColumn("CPU") { Text(Format.percent($0.cpuBusy)).monospacedDigit() }
            TableColumn("User") { Text(Format.percent($0.cpuUser)).monospacedDigit() }
            TableColumn("System") { Text(Format.percent($0.cpuSystem)).monospacedDigit() }
            TableColumn("Memory used") { Text(Format.bytes($0.memoryUsedBytes)).monospacedDigit() }
            TableColumn("Swap used") { Text(Format.bytes($0.swapUsedBytes)).monospacedDigit() }
            TableColumn("Pressure") { Text($0.pressure?.label ?? Format.unavailable) }
            TableColumn("Overhead") { Text(Format.percent($0.overheadFraction, digits: 2)).monospacedDigit() }
        }
    }
}
