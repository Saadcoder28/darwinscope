import AppKit
import SwiftUI
import Testing
@testable import DarwinScopeAppCore
@testable import DarwinScopeUI

/// Reads the names that the toolbar exposes to accessibility, in a window that is never shown.
/// A shown toolbar can differ: there, the Export menu was once named "Share" while this read "Export".
@MainActor @Suite(.serialized) struct ToolbarNameTests {
    @Test func toolbarControlsHaveNames() throws {
        let source = MockTelemetrySource()
        let model = MonitorModel(source: source)
        var generator = source.makeGenerator(interval: .seconds(1))
        model.receive(generator.next(date: Date(timeIntervalSince1970: 1_800_000_000)))
        let controller = NSHostingController(
            rootView: RootView(exporter: ReportExporter(model: model, origin: .sample))
        )
        controller.sceneBridgingOptions = [.toolbars]
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        window.setContentSize(CGSize(width: 1100, height: 700))
        #expect(waitUntil {
            let names = (window.toolbar?.items ?? []).compactMap(\.view).flatMap { exposedElements(in: $0) }.map(\.name)
            return Set(["Sampling interval", "Resume", "Export"]).isSubset(of: names)
        })
    }

    /// Each screen is recognized by a text that no other one has.
    @Test(arguments: RootView.Section.allCases) func opensOnTheChosenScreen(_ section: RootView.Section) {
        let model = MonitorModel(source: MockTelemetrySource(), detector: SampleFindingDetector())
        let profile = ProfileModel(
            source: MockProfileSource(), targets: ProfileTarget.testPrograms(in: URL(filePath: "/programs"))
        )
        let controller = NSHostingController(rootView: RootView(
            exporter: ReportExporter(model: model, origin: .sample), profile: profile, section: section
        ))
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        let text = switch section {
        case .dashboard: "Busiest processes"
        case .processes: "Select a process"
        case .history: "Everything kept"
        case .diagnostics: "No findings right now."
        case .profile: "Test program"
        }
        #expect(waitUntil { exposedElements(in: controller.view).contains { $0.name == text } })
    }
}
