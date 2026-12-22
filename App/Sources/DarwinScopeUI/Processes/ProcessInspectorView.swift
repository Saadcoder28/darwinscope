import DarwinScopeAppCore
import DarwinScopeTelemetry
import SwiftUI

struct ProcessInspectorView: View {
    let model: MonitorModel

    var body: some View {
        if let process = model.selectedSample {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header(process)
                    if let reason = process.metrics.missingReason {
                        Label(reason, systemImage: "lock").font(.callout)
                    }
                    if let metrics = process.metrics.value {
                        charts(process.identity)
                        facts(metrics)
                    }
                    // A new identity discards the threads of the previous selection.
                    ThreadsView(model: model, process: process).id(process.identity)
                }
                .padding(14)
            }
            .background(Theme.page)
        } else {
            ContentUnavailableView("Select a process", systemImage: "cursorarrow.click")
        }
    }

    private func header(_ process: ProcessSample) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(process.name).font(.title3.weight(.semibold)).foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            Text("PID \(String(process.identity.pid)), parent \(String(process.parentPID)), user \(String(process.userID))")
                .font(.caption).foregroundStyle(Theme.secondaryInk)
            if let path = process.executablePath {
                Text(path).font(.caption).foregroundStyle(Theme.secondaryInk)
                    .lineLimit(2).truncationMode(.middle).textSelection(.enabled).help(path)
            }
            if !model.isSelectionRunning {
                Label("Exited. These are its last readings.", systemImage: "stop.circle")
                    .font(.callout).foregroundStyle(Theme.ink)
            }
        }
    }

    @ViewBuilder private func charts(_ identity: ProcessIdentity) -> some View {
        let points = model.history.points(for: identity)
        let cpu = [TimePoint](points, value: { $0.cpuUsage })
        let memory = [TimePoint](points, bytes: { $0.footprintBytes })
        Card(title: "CPU", subtitle: "100% is one core") {
            TimeSeriesChart(
                name: "CPU", points: cpu,
                yDomain: AxisScale.cores(upTo: cpu.map(\.y).max() ?? 0),
                format: { Format.percent($0, digits: 0) },
                isCompact: true
            )
            .frame(height: 120)
        }
        Card(title: "Memory", subtitle: "Physical footprint") {
            TimeSeriesChart(
                name: "Memory", points: memory,
                yDomain: AxisScale.bytes(upTo: memory.map(\.y).max() ?? 0),
                format: { Format.bytes(UInt64(max($0, 0))) },
                isCompact: true
            )
            .frame(height: 120)
        }
    }

    private func facts(_ metrics: ProcessMetrics) -> some View {
        Card(title: "Totals") {
            VStack(spacing: 5) {
                fact("CPU time", Format.cpuTime(nanoseconds: metrics.cpuTimeNanoseconds))
                fact("Resident memory", Format.bytes(metrics.residentBytes))
                fact("Read from disk", Format.bytes(metrics.diskReadBytes))
                fact("Written to disk", Format.bytes(metrics.diskWrittenBytes))
                fact("Instructions per cycle", metrics.cycles == 0
                    ? Format.unavailable
                    : (Double(metrics.instructions) / Double(metrics.cycles))
                        .formatted(.number.precision(.fractionLength(2))))
            }
        }
    }

    private func fact(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).foregroundStyle(Theme.secondaryInk)
            Spacer()
            Text(value).monospacedDigit().foregroundStyle(Theme.ink)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

/// Threads are read only when asked for, and only where the inspection policy allows it.
private struct ThreadsView: View {
    let model: MonitorModel
    let process: ProcessSample

    @State private var detail: ProcessDetail?
    @State private var failure: String?
    @State private var isLoading = false

    var body: some View {
        Card(title: "Threads") {
            if !model.canInspect(process) {
                Label("Thread inspection is limited to DarwinScope's own test programs.", systemImage: "hand.raised")
                    .font(.callout).foregroundStyle(Theme.secondaryInk)
            } else {
                if let detail { list(detail) }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle").font(.callout)
                }
                Button(detail == nil ? "Read Threads" : "Read Again") { load() }
                    .disabled(isLoading || !model.isSelectionRunning)
            }
        }
    }

    private func list(_ detail: ProcessDetail) -> some View {
        LazyVStack(spacing: 5) {
            ForEach(detail.threads) { thread in
                HStack {
                    Text(thread.name ?? "Thread \(String(thread.id))").lineLimit(1)
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    Text(thread.state.rawValue).foregroundStyle(Theme.secondaryInk)
                    Text(Format.cpuTime(
                        nanoseconds: thread.userTimeNanoseconds &+ thread.systemTimeNanoseconds
                    ))
                    .monospacedDigit().foregroundStyle(Theme.ink)
                    .frame(minWidth: 60, alignment: .trailing)
                }
                .font(.caption)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func load() {
        isLoading = true
        failure = nil
        Task {
            defer { isLoading = false }
            do {
                detail = try await model.inspect(process)
            } catch {
                detail = nil
                failure = Self.message(for: error)
            }
        }
    }

    private static func message(for error: any Error) -> String {
        switch error {
        case ProcessInspectionError.notRunning: "The process is no longer running."
        case ProcessInspectionError.permissionDenied: "macOS does not allow reading this process."
        case ProcessInspectionError.systemError(let errno):
            "Could not read the threads: \(String(cString: strerror(errno)))"
        default: "Could not read the threads."
        }
    }
}
