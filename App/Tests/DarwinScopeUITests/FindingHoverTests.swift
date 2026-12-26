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
        for area in host.trackingAreas {
            let event = try #require(NSEvent.enterExitEvent(
                with: type, location: CGPoint(x: 820, y: 534), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()), userData: nil
            ))
            if type == .mouseEntered { host.mouseEntered(with: event) } else { host.mouseExited(with: event) }
        }
    }

    /// The part of the first row that holds "Show Process", which has no changing numbers.
    private func button() throws -> Data {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let area = CGRect(x: 775, y: host.isFlipped ? 52 : 520, width: 100, height: 28)
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: area))
        host.cacheDisplay(in: area, to: bitmap)
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    @Test mutating func aNewFindingMovesNoButtonUnderThePointer() throws {
        try receive { $0.count == 1 && $0[0].kind == .highProcessCPU }
        _ = try button()
        try movePointer(.mouseEntered)
        let before = try button()
        // All cores busy is more severe and has no button, so it would take the first row.
        try receive { $0.first?.kind == .cpuSaturation }
        #expect(try button() == before)
        try movePointer(.mouseExited)
        #expect(try button() != before)
    }
}
