import AppKit
import DarwinScopeTelemetry
import SwiftUI
import Testing
@testable import DarwinScopeAppCore
@testable import DarwinScopeUI

/// Lays out and draws each screen offscreen. Set DARWINSCOPE_RENDER_DIR to keep the images.
@MainActor @Suite(.serialized) struct RenderingTests {
    enum Appearance: String, CaseIterable, Sendable {
        case light, dark
        var name: NSAppearance.Name { self == .light ? .aqua : .darkAqua }
    }

    private func model(snapshots count: Int, scenario: MockTelemetrySource.Scenario = .cpuSpikes,
        policy: InspectionPolicy = .sampleData
    ) -> MonitorModel {
        let source = MockTelemetrySource(scenario: scenario)
        let model = MonitorModel(source: source, inspectionPolicy: policy)
        var generator = source.makeGenerator(interval: .seconds(1))
        for second in 0..<count {
            model.receive(generator.next(date: Date(timeIntervalSince1970: 1_800_000_000 + Double(second))))
        }
        return model
    }

    /// Draws the view and requires more than one color, so a blank result fails.
    private func render(
        _ view: some View, name: String, appearance: Appearance, size: CGSize = CGSize(width: 1100, height: 780)
    ) throws {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance.name)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        var colors: Set<NSColor> = []
        for x in stride(from: 0, to: bitmap.pixelsWide, by: 7) {
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 7) {
                if let color = bitmap.colorAt(x: x, y: y) { colors.insert(color) }
            }
        }
        #expect(colors.count > 5, "\(name) looks blank")
        if let directory = ProcessInfo.processInfo.environment["DARWINSCOPE_RENDER_DIR"] {
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(filePath: directory).appending(path: "\(name)-\(appearance.rawValue).png"))
        }
    }

    @Test(arguments: Appearance.allCases) func dashboard(appearance: Appearance) throws {
        try render(DashboardView(model: model(snapshots: 200)), name: "dashboard", appearance: appearance)
    }

    /// Tall enough to show what a window has to scroll to.
    @Test(arguments: Appearance.allCases) func wholeDashboard(appearance: Appearance) throws {
        try render(
            DashboardView(model: model(snapshots: 200)), name: "dashboard-whole", appearance: appearance,
            size: CGSize(width: 730, height: 1200)
        )
    }

    /// Pointed at the highest value, 45 kB/s, so that the label lies over the line and the dot.
    @Test(arguments: Appearance.allCases) func chartUnderThePointer(appearance: Appearance) throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let points = [20.0, 25, 22, 45, 30, 28].enumerated().map {
            TimePoint(id: $0.offset, x: start + Double($0.offset), y: $0.element * 1000, segment: 0)
        }
        try render(
            TimeSeriesChart(
                name: "Network received", points: points, yDomain: 0...50_000,
                format: { Format.bytesPerSecond($0) }, hoverDate: start + 3.2
            ).padding(),
            name: "chart-pointer", appearance: appearance, size: CGSize(width: 480, height: 220)
        )
    }

    /// A new chart has one reading, so one time to show and only a dot to draw.
    @Test func chartOfOneMoment() throws {
        let point = TimePoint(id: 0, x: Date(timeIntervalSince1970: 1_800_000_000), y: 0.4, segment: 0)
        try render(
            TimeSeriesChart(name: "CPU", points: [point], yDomain: 0...1, format: { Format.percent($0) }).padding(),
            name: "chart-moment", appearance: .light, size: CGSize(width: 480, height: 220)
        )
    }

    @Test func interfacesKeepTheirPlaces() {
        func interface(_ name: String, total: UInt64, rate: Double) -> NetworkInterface {
            let traffic = NetworkInterface.Traffic(bytes: total, packets: 1, bytesPerSecond: rate, packetsPerSecond: 1)
            return NetworkInterface(name: name, kind: .adapter, received: traffic, sent: traffic)
        }
        let network = NetworkSample(interfaces: [
            interface("en5", total: 0, rate: 0), interface("en1", total: 10, rate: 900), interface("en0", total: 500, rate: 1),
        ])
        #expect(NetworkInterfacesView.rows(network).map(\.name) == ["en0", "en1"])
    }

    @Test func dashboardBeforeAnyData() throws {
        try render(DashboardView(model: model(snapshots: 0)), name: "dashboard-empty", appearance: .light)
    }

    @Test(arguments: Appearance.allCases) func processes(appearance: Appearance) throws {
        let model = model(snapshots: 200)
        model.selection = model.latest?.processes.first { $0.name == "swift-frontend" }?.identity
        try render(ProcessesView(model: model), name: "processes", appearance: appearance)
    }

    @Test(arguments: ["Safari", "WindowServer"]) func inspectorWithoutPermission(name: String) throws {
        let model = model(snapshots: 60, policy: .nothing)
        model.selection = model.latest?.processes.first { $0.name == name }?.identity
        try render(
            ProcessInspectorView(model: model), name: "inspector-\(name)", appearance: .light,
            size: CGSize(width: 340, height: 780)
        )
    }

    @Test(arguments: HistoryView.Presentation.allCases)
    func history(presentation: HistoryView.Presentation) throws {
        // Longer than the buffer, with a pause, to cover trimming, downsampling and gaps.
        let source = MockTelemetrySource(scenario: .memoryPressure)
        let model = MonitorModel(source: source, history: TelemetryHistory(systemCapacity: 1500))
        var generator = source.makeGenerator(interval: .seconds(1))
        for second in 0..<1800 {
            let snapshot = generator.next(date: Date(timeIntervalSince1970: 1_800_000_000 + Double(second)))
            if !(900..<1100).contains(second) { model.receive(snapshot) }
        }
        #expect(model.history.system.count == 1500)
        try render(
            HistoryView(model: model, presentation: presentation),
            name: "history-\(presentation.rawValue)", appearance: .light
        )
    }

    @Test(arguments: Appearance.allCases) func savedHistory(appearance: Appearance) throws {
        // A week of minutes with a night missing.
        let points = (0..<10_080).filter { !(4000..<4500).contains($0) }.map { minute in
            TimePoint(
                id: minute, x: Date(timeIntervalSince1970: 1_800_000_000 + Double(minute) * 60),
                y: 0.3 + 0.2 * sin(Double(minute) / 200), segment: minute < 4000 ? 0 : 1
            )
        }
        let bytes = points.map { TimePoint(id: $0.id, x: $0.x, y: $0.y * 16e9, segment: $0.segment) }
        try render(
            SavedCharts(
                series: .init(cpu: points, memory: bytes, swap: []),
                physicalMemoryBytes: MockTelemetrySource().host.physicalMemoryBytes
            ),
            name: "saved-history", appearance: appearance
        )
    }

    @Test(arguments: Appearance.allCases) func wholeWindow(appearance: Appearance) throws {
        try render(
            RootView(exporter: ReportExporter(model: model(snapshots: 60), origin: .sample)), name: "window", appearance: appearance
        )
    }

    @Test(arguments: Appearance.allCases) func diagnostics(appearance: Appearance) throws {
        let source = MockTelemetrySource(scenario: .memoryPressure)
        let model = MonitorModel(source: source, detector: SampleFindingDetector())
        var generator = source.makeGenerator(interval: .seconds(1))
        for second in 0..<200 {
            model.receive(generator.next(date: Date(timeIntervalSince1970: 1_800_000_000 + Double(second))))
        }
        #expect(!model.findings.isEmpty)
        try render(DiagnosticsView(model: model) { _ in }, name: "diagnostics", appearance: appearance)
        let held = HeldFindings(Array(model.findings.dropFirst()))
        try render(DiagnosticsView(model: model, held: held) { _ in }, name: "diagnostics-held", appearance: appearance)
    }

    @Test(arguments: Appearance.allCases) func profile(appearance: Appearance) throws {
        let model = profileModel()
        try render(ProfileView(model: model), name: "profile-idle", appearance: appearance)
        for (second, report) in MockProfileSource.reports(for: .init(program: model.target.program, seconds: 30)).enumerated() {
            model.receive(report, date: Date(timeIntervalSince1970: 1_800_000_000 + Double(second)))
        }
        try render(ProfileView(model: model), name: "profile", appearance: appearance)
        try render(
            ProfileView(model: model), name: "profile-narrow", appearance: appearance, size: CGSize(width: 730, height: 780)
        )
    }

    private func profileModel() -> ProfileModel {
        ProfileModel(source: MockProfileSource(), targets: ProfileTarget.testPrograms(in: URL(filePath: "/programs")))
    }

    @Test func dashboardUnderMemoryPressure() throws {
        try render(
            DashboardView(model: model(snapshots: 120, scenario: .memoryPressure)),
            name: "dashboard-pressure", appearance: .light
        )
    }
}
