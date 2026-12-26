import AppKit
import DarwinScopeTelemetry
import SwiftUI
import Testing
@testable import DarwinScopeAppCore
@testable import DarwinScopeUI

/// Sends pointer events to the Diagnostics screen in a window that is never shown.
@MainActor @Suite(.serialized) struct FindingHoverTests {
    private let host: NSHostingView<DiagnosticsView>
    private let window: NSWindow
    private let model: MonitorModel
    private var generator: MockGenerator
    private var second = 0.0

    init() {
        let source = MockTelemetrySource()
        model = MonitorModel(source: source, detector: SampleFindingDetector())
        generator = source.makeGenerator(interval: .seconds(1))
        host = NSHostingView(rootView: DiagnosticsView(model: model) { _ in })
        host.frame = CGRect(x: 0, y: 0, width: 900, height: 600)
        window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
    }

    private mutating func receive(until isDone: ([Finding]) -> Bool) throws {
        for _ in 0..<200 {
            model.receive(generator.next(date: Date(timeIntervalSince1970: 1_800_000_000 + second)))
            second += 1
            if isDone(model.findings) { return }
        }
        Issue.record("The sample data never reached the expected findings.")
    }

    private func movePointer(_ type: NSEvent.EventType) throws {
        host.updateTrackingAreas()
        // Without an area nothing would receive the event, and the test would blame the view.
        try #require(!host.trackingAreas.isEmpty)
        for area in host.trackingAreas {
            let event = try #require(NSEvent.enterExitEvent(
                with: type, location: CGPoint(x: 820, y: 534), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()), userData: nil
            ))
            if type == .mouseEntered { host.mouseEntered(with: event) } else { host.mouseExited(with: event) }
        }
    }

    private var button: CGRect? {
        exposedElements(in: host).first { $0.name.hasPrefix("Show Process swift-frontend, PID") }?.frame
    }

    @Test mutating func aNewFindingMovesNoButtonUnderThePointer() throws {
        try receive { $0.count == 1 && $0[0].kind == .highProcessCPU }
        #expect(waitUntil { button != nil })
        try movePointer(.mouseEntered)
        let before = try #require(button)
        // All cores busy is more severe, so without the hold it would take the first row.
        try receive { $0.first?.kind == .cpuSaturation }
        #expect(waitUntil { exposedElements(in: host).contains { $0.name.hasPrefix("1 new.") } })
        // Failed twice for a reason not yet known, so say where the rows ended up.
        #expect(button == before, "Exposed: \(exposedElements(in: host).map { "\($0.name.prefix(40)) \($0.frame)" })")
        try movePointer(.mouseExited)
        #expect(waitUntil { button != nil && button != before })
    }
}
