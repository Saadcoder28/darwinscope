import DarwinScopeAppCore
import SwiftUI

public enum DataOrigin: Sendable {
    /// Invented data. The window says so for as long as it is shown.
    case sample
    case live
}

public struct RootView: View {
    public enum Section: String, CaseIterable, Identifiable, Sendable {
        case dashboard, processes, history, diagnostics, profile

        public var id: Self { self }
        var title: String {
            switch self {
            case .dashboard: "Dashboard"
            case .processes: "Processes"
            case .history: "History"
            case .diagnostics: "Diagnostics"
            case .profile: "Profile"
            }
        }
        var symbol: String {
            switch self {
            case .dashboard: "gauge.with.dots.needle.50percent"
            case .processes: "list.bullet.rectangle"
            case .history: "clock.arrow.circlepath"
            case .diagnostics: "stethoscope"
            case .profile: "chart.bar.xaxis"
            }
        }
    }

    private let exporter: ReportExporter
    private var model: MonitorModel { exporter.model }
    private var origin: DataOrigin { exporter.origin }
    private let launchProblem: String?
    /// Nil when there is nothing to take profiles with.
    private let profile: ProfileModel?
    @State private var section: Section?

    public init(exporter: ReportExporter, launchProblem: String? = nil, profile: ProfileModel? = nil, section: Section = .dashboard) {
        _section = State(initialValue: section)
        self.profile = profile
        self.launchProblem = launchProblem
        self.exporter = exporter
    }

    public var body: some View {
        NavigationSplitView {
            List(sections, selection: $section) { section in
                Label(section.title, systemImage: section.symbol)
            }
            .navigationSplitViewColumnWidth(min: 150, ideal: 170)
        } detail: {
            VStack(spacing: 0) {
                notices
                switch section ?? .dashboard {
                case .dashboard: DashboardView(model: model)
                case .processes: ProcessesView(model: model)
                case .history: HistoryView(model: model)
                case .diagnostics:
                    DiagnosticsView(model: model) { finding in
                        model.selection = finding.process
                        section = .processes
                    }
                case .profile:
                    if let profile { ProfileView(model: profile) }
                }
            }
            .navigationTitle((section ?? .dashboard).title)
            .toolbar {
                SamplingControls(model: model)
                ToolbarItem { ExportMenu(exporter: exporter) }
            }
        }
        .frame(minWidth: 900, minHeight: 560)
        .modifier(ReportSaving(exporter: exporter))
    }

    private var sections: [Section] {
        Section.allCases.filter { section in
            switch section {
            // Without a detector an empty Diagnostics screen would wrongly suggest that all is well.
            case .diagnostics: model.hasDiagnostics
            case .profile: profile != nil
            default: true
            }
        }
    }

    @ViewBuilder private var notices: some View {
        if origin == .sample {
            Notice(symbol: "theatermasks", text: "Sample data. These numbers are invented, not measured from this Mac.")
        }
        if let launchProblem {
            Notice(symbol: "exclamationmark.triangle", text: launchProblem)
        }
        if let problem = model.savedHistory?.problem {
            Notice(symbol: "exclamationmark.triangle", text: "Could not save history: \(problem)")
        }
        if model.status == .ended {
            Notice(symbol: "exclamationmark.triangle", text: "Sampling stopped unexpectedly. Choose Resume to start again.")
        }
        ForEach(model.latest?.issues ?? [], id: \.self) { issue in
            Notice(
                symbol: "exclamationmark.triangle",
                text: "Could not read \(issue.subsystem.rawValue) data: \(issue.message)"
            )
        }
    }
}

struct Notice: View {
    let symbol: String
    let text: String

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.callout)
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Opaque underneath, so the text stays readable whatever is behind the banner.
            .background(Theme.warning.opacity(0.18))
            .background(Theme.surface)
    }
}

struct SamplingControls: ToolbarContent {
    let model: MonitorModel

    static let intervals: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2), .seconds(5)]

    var body: some ToolbarContent {
        ToolbarItemGroup {
            Picker("Sampling interval", selection: Binding(
                get: { model.interval }, set: { model.setInterval($0) }
            )) {
                ForEach(Self.intervals, id: \.self) { interval in
                    Text("Every \(interval.formatted(.units(allowed: [.seconds, .milliseconds], width: .abbreviated)))")
                        .tag(interval)
                }
            }
            .accessibilityLabel("Sampling interval")
            .help("How often DarwinScope reads the system")
            Button(
                model.status == .running ? "Pause" : "Resume",
                systemImage: model.status == .running ? "pause.fill" : "play.fill"
            ) {
                if model.status == .running { model.pause() } else { model.start() }
            }
            .keyboardShortcut("r")
            .help(model.status == .running ? "Pause sampling (⌘R)" : "Resume sampling (⌘R)")
        }
    }
}
