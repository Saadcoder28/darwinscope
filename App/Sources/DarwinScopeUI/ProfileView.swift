import DarwinScopeAppCore
import DarwinScopeTelemetry
import SwiftUI

/// Samples one of DarwinScope's test programs and shows where its time goes.
struct ProfileView: View {
    @Bindable var model: ProfileModel

    /// More rows than this say little, because their shares are tiny.
    static let maximumRows = 20

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                controls
                if let report = model.report {
                    tiles(report)
                    rateCard
                    functionsCard(report)
                }
            }
            .padding(16)
        }
        .background(Theme.page)
    }

    private var isRunning: Bool { model.status == .running }

    private var controls: some View {
        Card(title: "Test program", subtitle: "DarwinScope starts it, takes samples of what it is doing, and ends it.") {
            HStack(spacing: 14) {
                Group {
                    Picker("Program", selection: $model.target) {
                        ForEach(model.targets) { Text($0.title).tag($0) }
                    }
                    Picker("Method", selection: $model.method) {
                        ForEach(ProfileModel.methods, id: \.self) { Text($0.title).tag($0) }
                    }
                    Picker("Length", selection: $model.seconds) {
                        ForEach(ProfileModel.lengths, id: \.self) { seconds in
                            Text(Duration.seconds(seconds).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated))).tag(seconds)
                        }
                    }
                }
                .fixedSize()
                .disabled(isRunning)
                Spacer()
                if isRunning {
                    Button("Stop", systemImage: "stop.fill") { model.stop() }.fixedSize()
                } else {
                    Button("Start", systemImage: "play.fill") { model.start() }.buttonStyle(.borderedProminent).fixedSize()
                }
            }
            Text(model.target.summary).font(.callout).foregroundStyle(Theme.secondaryInk)
            statusLine.font(.callout).foregroundStyle(Theme.ink)
        }
    }

    @ViewBuilder private var statusLine: some View {
        switch model.status {
        case .idle: EmptyView()
        case .running:
            Text(model.report.map { "Profiling, \(seconds($0)) so far" } ?? "Starting the program…").monospacedDigit()
        case .finished(.timeUp): Label("Finished", systemImage: "checkmark.circle")
        case .finished(.programEnded): Label("The program ended by itself. This is the result until then.", systemImage: "info.circle")
        case .stopped:
            Label(model.report == nil ? "Stopped before there was a result." : "Stopped. This is the result until then.", systemImage: "stop.circle")
        case .failed(let message): Label(message, systemImage: "exclamationmark.triangle")
        }
    }

    private func seconds(_ report: ProfileReport) -> String {
        report.seconds.formatted(.number.precision(.fractionLength(0))) + " s"
    }

    private func tiles(_ report: ProfileReport) -> some View {
        HStack(spacing: 14) {
            StatTile(label: "Samples", value: report.sampleCount.formatted(), note: "in \(seconds(report))")
            StatTile(
                label: "Sampling rate", value: model.rates.last.map { Self.rate($0.y) } ?? Format.unavailable,
                note: report.method == .adaptive ? "adaptive" : "fixed"
            )
            StatTile(label: "Changes seen", value: report.changeCount.formatted(), note: "in the program")
            StatTile(label: "Program CPU", value: Format.percent(report.programCores), note: "of one core")
            StatTile(
                label: "Profiler's cost", value: Format.percent(report.profilerShare, digits: 3),
                note: "of one core"
            )
        }
    }

    private static func rate(_ value: Double) -> String { "\(value.formatted(.number.precision(.fractionLength(0))))/s" }

    private var rateCard: some View {
        Card(title: "Sampling rate", subtitle: "Samples per second, averaged over about a second") {
            TimeSeriesChart(
                name: "Sampling rate", points: model.rates,
                yDomain: AxisScale.rate(upTo: model.rates.map(\.y).max() ?? 0), format: Self.rate
            )
            .frame(height: 150)
        }
    }

    private func functionsCard(_ report: ProfileReport) -> some View {
        Card(title: "Functions of \(report.program)", subtitle: "Estimated share of time, including time spent waiting") {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                GridRow {
                    Text("Function")
                    // Not `gridCellColumns(2)`, which leaves part of the card's width unused.
                    Text("Whole run")
                    Text("")
                    Text("Since the last change").fixedSize()
                    Text("")
                    Text("Samples").gridColumnAlignment(.trailing)
                }
                .font(.caption.weight(.medium)).foregroundStyle(Theme.secondaryInk)
                .accessibilityHidden(true)
                ForEach(Array(report.functions.prefix(Self.maximumRows).enumerated()), id: \.offset) { row($0.element) }
            }
            Text("The profiler's cost is the CPU time of its sampling thread. It leaves out the short pause of the program at each sample.")
                .font(.caption).foregroundStyle(Theme.secondaryInk)
            if report.functions.count > Self.maximumRows {
                Text("And \(report.functions.count - Self.maximumRows) more with smaller shares")
                    .font(.caption).foregroundStyle(Theme.secondaryInk)
            }
        }
    }

    private func row(_ function: ProfileReport.Function) -> some View {
        let name = function.name ?? "No known function"
        return GridRow {
            Text(name).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(function.name == nil ? Theme.secondaryInk : Theme.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(name)
                .accessibilityLabel(name)
                .accessibilityValue("\(Format.percent(function.share)) of the whole run, \(Format.percent(function.currentShare)) since the last change, \(function.samples) samples")
            Group {
                bar(function.share, color: Theme.blue)
                Text(Format.percent(function.share)).gridColumnAlignment(.trailing)
                bar(function.currentShare, color: Theme.aqua)
                Text(Format.percent(function.currentShare)).gridColumnAlignment(.trailing)
                Text(function.samples.formatted())
            }
            .foregroundStyle(Theme.ink)
            .accessibilityHidden(true)
        }
        .font(.callout.monospacedDigit())
    }

    private func bar(_ share: Double, color: Color) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.track)
                Capsule().fill(color).frame(width: proxy.size.width * min(max(share, 0), 1))
            }
        }
        .frame(height: 6)
    }
}

extension SamplingMethod {
    var title: String {
        switch self {
        case .adaptive: "Adaptive"
        case .fixed(let rate): "Fixed, \(Int(rate))/s"
        }
    }
}
