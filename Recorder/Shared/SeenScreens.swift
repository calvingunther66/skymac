import AppKit

/// The screens the person sees. The display that skymac works on out of sight is not one of them: no card, panel,
/// island, pointer or marker goes there, and the recorder leaves it out.
public enum SeenScreens {
    /// Knows that display by what skymac-display gives it.
    public static func isHidden(_ display: CGDirectDisplayID) -> Bool {
        CGDisplayVendorNumber(display) == 0x5359 && CGDisplayModelNumber(display) == 0x4D41 && CGDisplaySerialNumber(display) == 1
    }

    /// A test says which one is hidden.
    public static func seen<Screen>(_ all: [Screen], id: (Screen) -> CGDirectDisplayID?, isHidden: (CGDirectDisplayID) -> Bool = isHidden) -> [Screen] {
        all.filter { screen in id(screen).map { !isHidden($0) } ?? true }
    }
}

extension NSScreen {
    /// The first one is the main display, as in `screens`.
    public static var seen: [NSScreen] {
        SeenScreens.seen(screens, id: { $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID })
    }

    /// The one with the keyboard, or the first if that is not one the person sees.
    public static var seenMain: NSScreen? {
        let seen = seen
        return main.flatMap { seen.contains($0) ? $0 : nil } ?? seen.first
    }
}
