import AppKit

/// How far the menus of the app in front reach, so that the notch can shrink out of their way. It only reads, with the
/// Accessibility grant that skymac has for its work, and asks for nothing. Status items from the right are not looked at.
@MainActor
enum MenuReach {
    /// Free space between the menus and the notch.
    static let room: CGFloat = 8

    static func isCrowded(menuEnd: CGFloat?, rest: CGRect) -> Bool { menuEnd.map { $0 > rest.minX - room } ?? false }

    /// Where the last menu ends, from the left of the main screen. Nil without the grant, on any error, or with skymac in front.
    static func menuEnd() -> CGFloat? {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication, app != .current,
            let bar = element(AXUIElementCreateApplication(app.processIdentifier), kAXMenuBarAttribute),
            let last = (value(bar, kAXChildrenAttribute) as? [AXUIElement])?.last
        else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        guard let position = value(last, kAXPositionAttribute), AXValueGetValue(position as! AXValue, .cgPoint, &point),
            let extent = value(last, kAXSizeAttribute), AXValueGetValue(extent as! AXValue, .cgSize, &size)
        else { return nil }
        return point.x + size.width
    }

    private static func element(_ of: AXUIElement, _ name: String) -> AXUIElement? { value(of, name).map { $0 as! AXUIElement } }

    private static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        // An app that hangs must not hold skymac.
        AXUIElementSetMessagingTimeout(element, 0.2)
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
}
