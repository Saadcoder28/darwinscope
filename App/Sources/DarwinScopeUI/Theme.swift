import AppKit
import DarwinScopeTelemetry
import SwiftUI

/// Chart colors, chosen separately for light and dark. Text never uses a series color.
enum Theme {
    static let blue = dynamic(light: 0x257DE0, dark: 0x338CED)
    static let orange = dynamic(light: 0xF47230, dark: 0xE76624)
    static let aqua = dynamic(light: 0x00B894, dark: 0x00A888)

    static let surface = dynamic(light: 0xFFFFFF, dark: 0x191919)
    static let page = dynamic(light: 0xF9F9F9, dark: 0x0B0B0B)
    static let grid = dynamic(light: 0xE7E7E7, dark: 0x303030)
    static let track = dynamic(light: 0xE7E7E7, dark: 0x303030)
    static let ink = dynamic(light: 0x191919, dark: 0xEFEFEF)
    static let secondaryInk = dynamic(light: 0x666666, dark: 0x9C9C9C)

    static let good = dynamic(light: 0x0AAC23, dark: 0x0AAC23)
    static let warning = dynamic(light: 0xFBB315, dark: 0xFBB315)
    static let critical = dynamic(light: 0xDC3C3D, dark: 0xDC3C3D)

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return color(isDark ? dark : light)
        })
    }

    private static func color(_ hex: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

/// Status is always an icon and a word as well as a color.
extension MemoryPressure {
    var label: String {
        switch self {
        case .normal: "Normal"
        case .warning: "Warning"
        case .critical: "Critical"
        }
    }

    var symbol: String {
        switch self {
        case .normal: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .critical: "exclamationmark.octagon.fill"
        }
    }

    var color: Color {
        switch self {
        case .normal: Theme.good
        case .warning: Theme.warning
        case .critical: Theme.critical
        }
    }
}
