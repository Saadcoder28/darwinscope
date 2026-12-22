import DarwinScopeAppCore
import DarwinScopeTelemetry
import SwiftUI

/// The parts of used memory as shares of physical memory.
struct MemoryBreakdownView: View {
    let memory: MemorySample

    private struct Part: Identifiable {
        var name: String
        var bytes: UInt64
        var color: Color
        var id: String { name }
    }

    private var parts: [Part] {
        [
            Part(name: "App", bytes: memory.appBytes, color: Theme.blue),
            Part(name: "Wired", bytes: memory.wiredBytes, color: Theme.orange),
            Part(name: "Compressor", bytes: memory.compressorBytes, color: Theme.aqua),
        ]
    }

    /// The parts are separate kernel counters and can briefly add up to more than physical
    /// memory; the bar then scales to their sum so that it never overflows.
    private var whole: Double { Double(max(memory.physicalBytes, memory.usedBytes, 1)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { proxy in
                HStack(spacing: 2) {
                    ForEach(parts.filter { $0.bytes > 0 }) { part in
                        Rectangle().fill(part.color)
                            .frame(width: max(proxy.size.width * Double(part.bytes) / whole - 2, 1))
                    }
                    Rectangle().fill(Theme.track)
                }
                .clipShape(.capsule)
            }
            .frame(height: 8)
            .accessibilityHidden(true)
            ForEach(parts) { part in legend(part.name, part.bytes, color: part.color) }
            legend("Cached, free and other", UInt64(whole) - min(memory.usedBytes, UInt64(whole)),
                   color: Theme.track)
        }
    }

    private func legend(_ name: String, _ bytes: UInt64, color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(name).foregroundStyle(Theme.secondaryInk)
            Spacer()
            Text(Format.bytes(bytes)).monospacedDigit().foregroundStyle(Theme.ink)
        }
        .font(.caption)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(Format.bytes(bytes))
    }
}
