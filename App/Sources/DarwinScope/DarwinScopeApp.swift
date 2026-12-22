import AppKit
import DarwinScopeAppCore
import DarwinScopeUI
import SwiftUI

@main
struct DarwinScopeApp: App {
    // Replaced by the live engine once it is integrated.
    @State private var model = MonitorModel(
        source: MockTelemetrySource(), inspectionPolicy: .sampleData
    )

    init() {
        // A binary started by `swift run` has no bundle, so it would get no Dock icon or menus.
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        Window("DarwinScope", id: "main") {
            RootView(model: model, origin: .sample)
                .onAppear {
                    model.start()
                    NSApplication.shared.activate()
                }
        }
        .defaultSize(width: 1180, height: 780)
    }
}
