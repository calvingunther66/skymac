import AppKit

// A window for skymac's tests. Everything in it only counts. It prints each action and
// opens behind other windows without taking the focus. `--rows N` adds a list of N messages
// and answers every accessibility call slowly, as Mail does with a full mailbox.
setvbuf(stdout, nil, _IONBF, 0)

// Whoever started it may end without closing it, as a test that crashes does.
let parent = DispatchSource.makeProcessSource(identifier: getppid(), eventMask: .exit, queue: .main)
parent.setEventHandler { exit(0) }
parent.resume()
if getppid() == 1 { exit(0) }

@MainActor
final class Fixture: NSObject, NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private var window: NSWindow!
    private let rows = CommandLine.arguments.firstIndex(of: "--rows").flatMap { Int(CommandLine.arguments[$0 + 1]) } ?? 0
    private let status = NSTextField(labelWithString: "Nothing yet")

    func applicationDidFinishLaunching(_: Notification) {
        let field = NSTextField(string: "")
        field.placeholderString = "Note"
        field.setAccessibilityIdentifier("note-field")
        let secret = NSSecureTextField(string: "")
        secret.placeholderString = "Passcode"
        secret.setAccessibilityIdentifier("secret-field")
        let icon = NSButton(title: "", target: self, action: #selector(pressed))
        icon.bezelStyle = .rounded
        icon.setAccessibilityIdentifier("icon")
        icon.widthAnchor.constraint(equalToConstant: 60).isActive = true
        let stack = NSStackView(views: [
            status, field, secret, button("Count", "count-button"), button("Delete", "delete-button"), button("Send", "send-button"),
            // Its name does not say what it does. Its id does.
            button("Go", "delete-all"), icon,
        ])
        if rows > 0 { stack.addArrangedSubview(list()) }
        stack.orientation = .vertical
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 24, bottom: 16, right: 24)
        window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 280, height: 330), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "skymac fixture"
        window.contentView = stack
        window.orderBack(nil)
        print("ready")
    }

    private func list() -> NSView {
        let table = NSTableView()
        for name in ["From", "Subject", "Date"] {
            let column = NSTableColumn(identifier: .init(name))
            column.title = name
            column.width = 75
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.heightAnchor.constraint(equalToConstant: 160).isActive = true
        scroll.widthAnchor.constraint(equalToConstant: 260).isActive = true
        let slow = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, 0) { _, _ in usleep(1500) }
        CFRunLoopAddObserver(CFRunLoopGetMain(), slow, .commonModes)
        return scroll
    }

    func numberOfRows(in _: NSTableView) -> Int { rows }
    func tableView(_: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        NSTextField(labelWithString: "\(column?.title ?? "") \(row + 1)")
    }

    private func button(_ title: String, _ id: String) -> NSButton {
        let button = NSButton(title: title, target: self, action: #selector(pressed))
        button.setAccessibilityIdentifier(id)
        return button
    }

    @objc private func pressed(_ sender: NSButton) {
        status.stringValue = "Pressed \(sender.accessibilityIdentifier())"
        print(status.stringValue)
    }
}

let fixture = Fixture()
NSApplication.shared.delegate = fixture
NSApp.setActivationPolicy(.regular)
NSApp.run()
