import AppKit
import SwiftUI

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
        // The app has no Dock icon, so nothing else would bring it forward.
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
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
