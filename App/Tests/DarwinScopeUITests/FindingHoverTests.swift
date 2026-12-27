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
        // Starts out holding an empty list, so that the first pointer event shows when it arrives.
        host = NSHostingView(rootView: DiagnosticsView(model: model, held: HeldFindings([])) { _ in })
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

    private func isExposed(_ matches: (String) -> Bool) -> Bool {
        exposedElements(in: host).contains { matches($0.name) }
    }

    @Test mutating func aChangeMovesNoButtonUnderThePointer() throws {
        try receive { $0.count == 2 && $0[0].kind == .cpuSaturation && $0[1].kind == .highProcessCPU }
        #expect(waitUntil { isExposed { $0.hasPrefix("2 new.") } })
        // In a window that is never shown, SwiftUI ignores some pointer events, above all those
        // that follow soon after the view was made. So this repeats the event until it arrives.
        try #require(try waitUntil {
            try movePointer(.mouseEntered)
            return button != nil && !isExposed { $0.contains(" new.") }
        }, "The pointer never arrived.")
        let before = try #require(button)

        // Once the cores are less busy, that finding would leave the first row without the hold.
        try receive { $0.first?.kind == .highProcessCPU }
        #expect(waitUntil { isExposed { $0.hasPrefix("All cores are busy") && !$0.contains("Since") } })
        #expect(button == before)

        #expect(try waitUntil {
            try movePointer(.mouseExited)
            return button != nil && button != before
        })
    }
}
