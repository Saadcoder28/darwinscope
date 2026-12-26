import DarwinScopeAppCore
import DarwinScopeTelemetry
import SwiftUI

struct DiagnosticsView: View {
    let model: MonitorModel
    /// Opens the process list with this finding's process selected.
    let showProcess: (Finding) -> Void

    /// Set while the pointer is over the list, so that a new finding does not move a button away
    /// from under it.
    @State private var held: HeldFindings?

    init(model: MonitorModel, held: HeldFindings? = nil, showProcess: @escaping (Finding) -> Void) {
        self.model = model
        self.showProcess = showProcess
        _held = State(initialValue: held)
    }

    var body: some View {
        let rows = (held ?? HeldFindings(model.findings)).rows(latest: model.findings)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if rows.ongoing.isEmpty {
                    Label("No findings right now.", systemImage: "checkmark.circle")
                        .foregroundStyle(Theme.ink).padding(.vertical, 8)
                } else {
                    section("Now", rows.ongoing)
                }
                if !rows.ended.isEmpty { section("Ended recently", rows.ended) }
                Text("A finding is a measurement that crossed a limit, not proof of a fault. Findings take from seconds to several minutes to appear. Short events between readings can be missed.")
                    .font(.caption).foregroundStyle(Theme.secondaryInk)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Over the list rather than in it, so that it moves nothing either.
        .overlay(alignment: .topTrailing) {
            if rows.newCount > 0 {
                Text("\(rows.newCount) new. Move the pointer off the list to update it.")
                    .font(.callout).foregroundStyle(Theme.ink)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Theme.surface, in: .capsule)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .allowsHitTesting(false)
            }
        }
        .onHover { held = $0 ? HeldFindings(model.findings) : nil }
        .background(Theme.page)
    }

    private func section(_ title: String, _ findings: [Finding]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
            ForEach(findings) { row($0) }
        }
    }

    private func row(_ finding: Finding) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: finding.severity.symbol).font(.title3).foregroundStyle(finding.severity.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(finding.title).font(.body.weight(.semibold)).foregroundStyle(Theme.ink)
                    Text(finding.severity.label).font(.caption).foregroundStyle(Theme.secondaryInk)
                    Spacer()
                    Text(period(finding)).font(.caption).monospacedDigit().foregroundStyle(Theme.secondaryInk)
                }
                if let process = finding.process {
                    Text(finding.processName ?? "PID \(String(process.pid))").foregroundStyle(Theme.ink)
                }
                ForEach(finding.evidenceLines, id: \.self) { line in
                    Text(line).monospacedDigit().foregroundStyle(Theme.ink)
                }
                Text(finding.advice).foregroundStyle(Theme.secondaryInk).fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout)
            .accessibilityElement(children: .combine)
            if let process = finding.process {
                Button("Show Process") { showProcess(finding) }
                    // Read out on its own, "Show Process" would not say which.
                    .accessibilityLabel("Show Process \(finding.processName.map { "\($0), " } ?? "")PID \(String(process.pid))")
            }
        }
        .padding(12)
        .background(Theme.surface, in: .rect(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.ink.opacity(0.1)) }
    }

    private func period(_ finding: Finding) -> String {
        let format = Date.FormatStyle.dateTime.hour().minute().second()
        guard let end = finding.end else { return "Since \(finding.start.formatted(format))" }
        return "\(finding.start.formatted(format)) to \(end.formatted(format))"
    }
}

/// An icon and a word as well as a color, as for memory pressure.
extension Finding.Severity {
    var label: String {
        switch self {
        case .notice: "Notice"
        case .warning: "Warning"
        case .critical: "Critical"
        }
    }

    var symbol: String {
        switch self {
        case .notice: "info.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .critical: "exclamationmark.octagon.fill"
        }
    }

    var color: Color {
        switch self {
        case .notice: Theme.blue
        case .warning: Theme.warning
        case .critical: Theme.critical
        }
    }
}
