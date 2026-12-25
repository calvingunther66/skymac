import AppKit
import Recorder

/// Shown while one of skymac's windows is in front. Without it, Copy, Paste and Close have no shortcuts.
@MainActor
enum MainMenu {
    static func make() -> NSMenu {
        let target = MenuActions.shared
        let menu = NSMenu()
        add(to: menu, "skymac", [
            item("Settings…", #selector(MenuActions.settings), ",", target: target), .separator(),
            item("Hide skymac", #selector(NSApplication.hide), "h"), .separator(),
            item("Quit skymac", #selector(NSApplication.terminate), "q"),
        ])
        add(to: menu, "Edit", [
            item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "Z"), .separator(),
            item("Cut", #selector(NSText.cut), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste), "v"), item("Select All", #selector(NSText.selectAll), "a"),
        ])
        let window = add(to: menu, "Window", [
            item("Close", #selector(NSWindow.performClose), "w"), item("Minimise", #selector(NSWindow.performMiniaturize), "m"),
        ])
        NSApp.windowsMenu = window
        return menu
    }

    @discardableResult
    private static func add(to menu: NSMenu, _ title: String, _ items: [NSMenuItem]) -> NSMenu {
        let submenu = NSMenu(title: title)
        submenu.items = items
        let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        entry.submenu = submenu
        menu.addItem(entry)
        return submenu
    }

    private static func item(_ title: String, _ action: Selector, _ key: String, target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target
        return item
    }
}

@MainActor
private final class MenuActions: NSObject {
    static let shared = MenuActions()
    @objc func settings() { RecorderHost.shared.showSettings() }
}
