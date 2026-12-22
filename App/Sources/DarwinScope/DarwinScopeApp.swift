import AppKit
import DarwinScopeAppCore
import DarwinScopeEngine
import DarwinScopeUI
import SwiftUI

@main
struct DarwinScopeApp: App {
    @State private var model: MonitorModel
    private let origin: DataOrigin

    init() {
        // Invented data, for screenshots and demonstrations that must not show real processes.
        if CommandLine.arguments.contains("--sample-data") {
            origin = .sample
            model = MonitorModel(source: MockTelemetrySource(), inspectionPolicy: .sampleData)
        } else {
            origin = .live
            // No process may be inspected in detail until there are test workloads to allow.
            model = MonitorModel(source: LiveTelemetrySource(), inspectionPolicy: .nothing)
        }
        // A binary started by `swift run` has no bundle, so it would get no Dock icon or menus.
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        Window("DarwinScope", id: "main") {
            RootView(model: model, origin: origin)
                .onAppear {
                    model.start()
                    NSApplication.shared.activate()
                }
        }
        .defaultSize(width: 1180, height: 780)
    }
}
