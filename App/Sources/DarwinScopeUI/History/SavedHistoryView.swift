import DarwinScopeAppCore
import DarwinScopeTelemetry
import SwiftUI

/// Charts of the averages saved on disk, across launches of the app.
struct SavedHistoryView: View {
    let saved: SavedHistory
    let range: SavedRange
    let host: HostInfo

    @State private var series: SavedCharts.Series?
    @State private var failure: String?
    @State private var isConfirmingDelete = false

    var body: some View {
        VStack(spacing: 0) {
            if let failure {
                Notice(symbol: "exclamationmark.triangle", text: failure)
            }
            if let series {
                SavedCharts(series: series, physicalMemoryBytes: host.physicalMemoryBytes)
            } else {
                ProgressView("Reading saved history").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                Text("Averages for every \(range.resolution == .minute ? "minute" : "10 seconds"). Short spikes look lower than they were. Processes are not saved.")
                    .font(.caption).foregroundStyle(Theme.secondaryInk)
                Spacer()
                Button("Delete Saved History…", role: .destructive) { isConfirmingDelete = true }
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
        }
        // Restarts when the range changes and stops when the view goes away.
        .task(id: range) {
            series = nil
            while !Task.isCancelled {
                await load()
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
        .confirmationDialog("Delete all saved history?", isPresented: $isConfirmingDelete) {
            Button("Delete", role: .destructive) {
                Task {
                    do {
                        try await saved.deleteAll()
                        await load()
                    } catch { failure = "Could not delete the saved history: \(error)" }
                }
            }
        } message: {
            Text("This cannot be undone.")
        }
    }

    private func load() async {
        do {
            let loaded = SavedCharts.Series(
                cpu: try await saved.points(of: .cpuBusy, in: range),
                memory: try await saved.points(of: .memoryUsedBytes, in: range),
                swap: try await saved.points(of: .swapUsedBytes, in: range)
            )
            guard !Task.isCancelled else { return }
            series = loaded
            failure = nil
        } catch {
            failure = "Could not read the saved history: \(error)"
        }
    }
}

struct SavedCharts: View {
    struct Series {
        var cpu: [TimePoint]
        var memory: [TimePoint]
        var swap: [TimePoint]
    }

    let series: Series
    let physicalMemoryBytes: UInt64

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                card("CPU", "Share of all cores", series.cpu, 0...1) { Format.percent($0, digits: 0) }
                card(
                    "Memory used", "App, wired and compressor", series.memory,
                    0...Double(max(physicalMemoryBytes, 1))
                ) { Format.bytes(UInt64(max($0, 0))) }
                card("Swap used", nil, series.swap, AxisScale.bytes(upTo: series.swap.map(\.y).max() ?? 0)) {
                    Format.bytes(UInt64(max($0, 0)))
                }
            }
            .padding(16)
        }
    }

    private func card(
        _ title: String, _ subtitle: String?, _ points: [TimePoint],
        _ domain: ClosedRange<Double>, format: @escaping (Double) -> String
    ) -> some View {
        Card(title: title, subtitle: subtitle) {
            TimeSeriesChart(name: title, points: points, yDomain: domain, format: format, showsDates: true)
                .frame(height: 130)
        }
    }
}
