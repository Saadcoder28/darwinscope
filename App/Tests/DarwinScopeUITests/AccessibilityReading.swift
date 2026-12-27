import AppKit

/// What a view exposes to VoiceOver, read inside this process, so that the window need not be shown.
struct ExposedElement {
    let name: String
    let frame: CGRect
}

@MainActor func exposedElements(in root: NSView) -> [ExposedElement] {
    // SwiftUI builds these elements only once an assistive app seems to be running.
    let application = NSApplication.shared as AnyObject
    let attribute = "AXEnhancedUserInterface" as NSString
    let setter = NSSelectorFromString("accessibilitySetValue:forAttribute:")
    _ = application.perform(setter, with: NSNumber(value: true), with: attribute)
    return collect(root)
}

@MainActor private func collect(_ element: Any) -> [ExposedElement] {
    let object = element as AnyObject
    func read(_ property: String) -> Any? {
        let selector = NSSelectorFromString(property)
        return object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() : nil
    }
    let frame = (element as? NSAccessibilityElementProtocol)?.accessibilityFrame() ?? .null
    let properties = [
        "accessibilityLabel", "accessibilityTitle", "accessibilityValue", "accessibilityValueDescription",
    ]
    let own = properties.compactMap { property in
        read(property).flatMap { ($0 as? NSAttributedString)?.string ?? $0 as? String }
    }.map { ExposedElement(name: $0, frame: frame) }
    return own + ((read("accessibilityChildren") as? [Any]) ?? []).flatMap { collect($0) }
}

/// Lets the main run loop work until the condition holds. False after ten seconds.
@MainActor func waitUntil(_ condition: () throws -> Bool) rethrows -> Bool {
    let limit = Date().addingTimeInterval(10)
    while try !condition() {
        if Date() > limit { return false }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    return true
}
