import AppKit
import DarwinScopeAppCore
import DarwinScopeDiagnostics
import DarwinScopeEngine
import DarwinScopeUI
import Foundation
import SwiftUI

@main
struct DarwinScopeApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model: MonitorModel
    @State private var exporter: ReportExporter
    @State private var profile: ProfileModel
    private let launchProblem: String?
    private let firstScreen: RootView.Section

    init() {
        firstScreen = Self.firstScreen
        // The test programs are built next to the app's own binary, in the bundle too.
        let folder = (Bundle.main.executableURL ?? URL(filePath: CommandLine.arguments[0])).resolvingSymlinksInPath()
            .deletingLastPathComponent()
        let targets = ProfileTarget.testPrograms(in: folder)
        // Invented data, for screenshots and demonstrations that must not show real processes.
        if CommandLine.arguments.contains("--sample-data") {
            launchProblem = nil
            let model = MonitorModel(
                source: MockTelemetrySource(), inspectionPolicy: .sampleData, detector: SampleFindingDetector()
            )
            self.model = model
            exporter = ReportExporter(model: model, origin: .sample)
            profile = ProfileModel(source: MockProfileSource(), targets: targets)
        } else {
            // No process may be inspected in detail until there are test workloads to allow.
            var saved: SavedHistory?
            var problem: String?
            do {
                saved = try SavedHistory(folder: Self.historyFolder)
            } catch {
                // Still useful without it, so say so and carry on.
                problem = "History is not being saved: \(error)"
            }
            launchProblem = problem
            let model = MonitorModel(
                source: LiveTelemetrySource(), inspectionPolicy: .nothing, savedHistory: saved,
                detector: BottleneckDetector()
            )
            self.model = model
            exporter = ReportExporter(model: model, origin: .live)
            profile = ProfileModel(source: LiveProfileSource(), targets: targets)
        }
        // A binary started by `swift run` has no bundle, so it would get no Dock icon or menus.
        NSApplication.shared.setActivationPolicy(.regular)
    }

    /// `--screen <name>`, for measurements. A wrong name ends the app, because opening another
    /// screen instead would spoil the measurement unnoticed.
    private static var firstScreen: RootView.Section {
        let arguments = CommandLine.arguments
        guard let option = arguments.firstIndex(of: "--screen") else { return .dashboard }
        let name = option + 1 < arguments.count ? arguments[option + 1] : ""
        guard let screen = RootView.Section(rawValue: name) else {
            let names = RootView.Section.allCases.map(\.rawValue).joined(separator: ", ")
            FileHandle.standardError.write(Data("DarwinScope: --screen needs one of \(names)\n".utf8))
            exit(EX_USAGE)
        }
        return screen
    }

    /// `--history-folder <path>` keeps development runs away from the real history.
    private static var historyFolder: URL {
        let arguments = CommandLine.arguments
        if let option = arguments.firstIndex(of: "--history-folder"), option + 1 < arguments.count {
            return URL(filePath: arguments[option + 1], directoryHint: .isDirectory)
        }
        return .applicationSupportDirectory.appending(path: "DarwinScope", directoryHint: .isDirectory)
    }

    var body: some Scene {
        Window("DarwinScope", id: "main") {
            RootView(exporter: exporter, launchProblem: launchProblem, profile: profile, section: firstScreen)
                .onAppear {
                    delegate.model = model
                    delegate.profile = profile
                    model.start()
                    NSApplication.shared.activate()
                }
        }
        .defaultSize(width: 1180, height: 780)
        .commands { ExportCommands(exporter: exporter) }
    }
}

/// Holds up quitting for the moment it takes to save the readings still in memory, and to end a
/// profile. Quitting in the middle of a sample could leave the test program paused for good.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: MonitorModel?
    var profile: ProfileModel?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let isProfiling = profile?.status == .running
        let saved = model?.savedHistory
        guard isProfiling || saved != nil else { return .terminateNow }
        profile?.stop()
        model?.pause()
        Task {
            // The profiler looks for the end between short stretches of sampling and tells nobody
            // when it is done, so this leaves it ample time.
            if isProfiling { try? await Task.sleep(for: .milliseconds(500)) }
            await saved?.close()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
