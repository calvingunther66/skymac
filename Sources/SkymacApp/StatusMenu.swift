import AppKit

/// The menu bar item. skymac has no Dock icon.
@MainActor
final class StatusMenu: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let actions: [() -> Void]

    init(
        talk: @escaping () -> Void, dryRun: @escaping () -> Void,
        permissions: @escaping () -> Void
    ) {
        actions = [talk, dryRun, permissions]
        super.init()
        item.button?.image = NSImage(
            systemSymbolName: "cursorarrow.rays", accessibilityDescription: "skymac")
        let menu = NSMenu()
        for (tag, title) in ["Talk to Claude", "Dry Run…", "Permissions…"].enumerated() {
            let entry = menu.addItem(withTitle: title, action: #selector(run), keyEquivalent: "")
            entry.target = self
            entry.tag = tag
        }
        menu.addItem(.separator())
        menu.addItem(
            withTitle: "Quit skymac", action: #selector(NSApplication.terminate),
            keyEquivalent: "q")
        item.menu = menu
    }

    @objc private func run(_ entry: NSMenuItem) { actions[entry.tag]() }
}
