import AppKit

// A window for skymac's tests. Everything in it only counts. It prints each action and
// opens behind other windows without taking the focus.
setvbuf(stdout, nil, _IONBF, 0)

@MainActor
final class Fixture: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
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
        stack.orientation = .vertical
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 24, bottom: 16, right: 24)
        window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 280, height: 330), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "skymac fixture"
        window.contentView = stack
        window.orderBack(nil)
        print("ready")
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
