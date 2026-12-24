import AppKit

/// The menu bar item. skymac has no Dock icon. The icon is filled while Claude works.
@MainActor
final class StatusMenu: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let actions: [() -> Void]
    private let doing = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var stopItem: NSMenuItem?

    init(
        talk: @escaping () -> Void, stop: @escaping () -> Void, dryRun: @escaping () -> Void,
        permissions: @escaping () -> Void
    ) {
        actions = [talk, stop, dryRun, permissions]
        super.init()
        let menu = NSMenu()
        menu.autoenablesItems = false
        doing.isEnabled = false
        menu.addItem(doing)
        for (tag, title) in ["Talk to Claude", "Stop", "Dry Run…", "Permissions…"].enumerated() {
            let entry = menu.addItem(withTitle: title, action: #selector(run), keyEquivalent: "")
            entry.target = self
            entry.tag = tag
            if tag == 1 { stopItem = entry }
        }
        menu.addItem(.separator())
        menu.addItem(
            withTitle: "Quit skymac", action: #selector(NSApplication.terminate),
            keyEquivalent: "q")
        item.menu = menu
        show(nil)
    }

    /// What is being worked on, and where.
    func show(_ request: String?) {
        item.button?.image = NSImage(
            systemSymbolName: request == nil ? "cursorarrow.rays" : "cursorarrow.motionlines",
            accessibilityDescription: request == nil ? "skymac" : "skymac, working")
        item.button?.contentTintColor = request == nil ? nil : .systemOrange
        doing.isHidden = request == nil
        doing.title = "Claude Code: \(request?.prefix(60) ?? "")"
        stopItem?.isEnabled = request != nil
    }

    @objc private func run(_ entry: NSMenuItem) { actions[entry.tag]() }
}
