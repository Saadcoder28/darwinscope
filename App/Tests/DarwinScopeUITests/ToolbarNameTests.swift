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
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        let names = (window.toolbar?.items ?? []).compactMap(\.view).flatMap { names(of: $0) }
        for name in ["Sampling interval", "Resume", "Export"] { #expect(names.contains(name)) }
    }

    private func names(of element: Any) -> [String] {
        let object = element as AnyObject
        func read(_ property: String) -> Any? {
            let selector = NSSelectorFromString(property)
            return object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() : nil
        }
        let own = ["accessibilityLabel", "accessibilityTitle"].compactMap { property in
            read(property).flatMap { ($0 as? NSAttributedString)?.string ?? $0 as? String }
        }
        return own + ((read("accessibilityChildren") as? [Any]) ?? []).flatMap { names(of: $0) }
    }
}
