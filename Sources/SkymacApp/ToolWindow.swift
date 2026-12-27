import AppKit
import SwiftUI

extension NSWindow {
    /// In front of every app, because the person asked for it. An app without a Dock icon may ask macOS to be the active one, and macOS
    /// often says no after a click in the menu bar. The window would then open behind the others.
    func comeForward() {
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        orderFrontRegardless()
    }
}

/// An ordinary window, made the first time it is shown.
@MainActor
final class ToolWindow<Content: View> {
    private let title: String
    private let content: () -> Content
    private var window: NSWindow?

    init(_ title: String, content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    func show() {
        let window = self.window ?? make()
        self.window = window
        window.comeForward()
    }

    private func make() -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: content()))
        window.title = "skymac: " + title
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }
}
