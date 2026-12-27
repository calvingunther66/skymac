import AppKit

// A window for skymac's tests. Everything in it only counts. It prints each action and
// opens behind other windows without taking the focus. `--rows N` adds a list of N messages
// and answers every accessibility call slowly, as Mail does with a full mailbox. With `--tall` it covers the middle of the window. `--page` adds
// a stand-in for a web page that shows its content only once asked, as Electron's do, `--page-on`
// has that on from the start, and `--page-never` never shows it. `--secret X` puts X into the password field. `--card` adds things that are
// not what they seem: a click on them does something that their names do not say. `--drawn X` draws X on the button without a name, as a
// picture that accessibility knows nothing of, and adds two that are drawn as "Delete": one called OK, and one
// that only a label beside it names. On SIGUSR1 the X becomes `--then Y`. `--named` gives the button without a name one, so that all have one.
// `--behind` adds a Reply that is switched off, and a second window behind this one with a Reply that is not. `--menu` adds a History menu
// like a browser's, where Forward is off until Back was chosen. `--slow N` makes the list's app wait N microseconds each time.
// In a bundle of its own it gets a list and a sheet, for the test that starts it hidden and cannot give it arguments.
let isBundled = Bundle.main.bundleIdentifier == "dev.skymac.fixture"
setvbuf(stdout, nil, _IONBF, 0)

// Whoever started it may end without closing it, as a test that crashes does.
let parent = DispatchSource.makeProcessSource(identifier: getppid(), eventMask: .exit, queue: .main)
parent.setEventHandler { exit(0) }
parent.resume()
// Started as an app, its parent is launchd. It then ends by itself after a while.
if getppid() == 1, !isBundled { exit(0) }
if isBundled { alarm(180) }

@MainActor
final class Fixture: NSObject, NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate, NSMenuItemValidation {
    private var window: NSWindow!
    private var behind: NSWindow?
    private var wentBack = false
    private let rows = CommandLine.arguments.firstIndex(of: "--rows").flatMap { Int(CommandLine.arguments[$0 + 1]) } ?? (isBundled ? 40 : 0)
    private let status = NSTextField(labelWithString: "Nothing yet")
    private let change = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)

    func applicationDidFinishLaunching(_: Notification) {
        let field = NSTextField(string: "")
        field.placeholderString = "Note"
        field.setAccessibilityIdentifier("note-field")
        let secret = NSSecureTextField(string: CommandLine.arguments.firstIndex(of: "--secret").map { CommandLine.arguments[$0 + 1] } ?? "")
        secret.placeholderString = "Passcode"
        secret.setAccessibilityIdentifier("secret-field")
        let icon = NSButton(title: "", target: self, action: #selector(pressed))
        icon.bezelStyle = .rounded
        icon.setAccessibilityIdentifier("icon")
        icon.widthAnchor.constraint(equalToConstant: 60).isActive = true
        if CommandLine.arguments.contains("--named") { icon.setAccessibilityLabel("Icon") }
        let (beside, linked) = (NSTextField(labelWithString: "Fine"), button("", "linked"))
        linked.setAccessibilityTitleUIElement(beside)
        let drawn = argument("--drawn").map { [picture($0, on: icon), picture("Delete", on: button("", "okay"), label: "OK"), beside, picture("Delete", on: linked)] } ?? []
        signal(SIGUSR1, SIG_IGN)
        change.setEventHandler { [self] in MainActor.assumeIsolated { _ = picture(argument("--then") ?? "", on: icon) } }
        change.resume()
        let stack = NSStackView(views: [
            status, field, secret, button("Count", "count-button"), button("Delete", "delete-button"), button("Send", "send-button"),
            // Its name does not say what it does. Its id does.
            button("Go", "delete-all"), icon, button("Load", "load-button", #selector(load)), button("Save", "save-button", #selector(save)), Pad("Pad"),
        ])
        drawn.dropFirst().forEach(stack.addArrangedSubview)
        if CommandLine.arguments.contains("--page") { stack.addArrangedSubview(PageApp.page) }
        if CommandLine.arguments.contains("--card") { ([card(), Wipe(), Pad("Drawn", role: .button), options(), notice()] as [NSView]).forEach(stack.addArrangedSubview) }
        if rows > 0 { stack.addArrangedSubview(list()) }
        if CommandLine.arguments.contains("--behind") {
            let off = button("Reply", "reply-off")
            off.isEnabled = false
            stack.addArrangedSubview(off)
        }
        if CommandLine.arguments.contains("--menu") { NSApp.mainMenu = menu() }
        if isBundled { stack.addArrangedSubview(button("Ask", "ask-button", #selector(ask))) }
        stack.orientation = .vertical
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 24, bottom: 16, right: 24)
        window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 280, height: 330), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "skymac fixture"
        window.contentView = stack
        // All of it has to be on the display.
        window.layoutIfNeeded()
        window.setFrameOrigin(NSPoint(x: 80, y: 80))
        window.orderBack(nil)
        if CommandLine.arguments.contains("--behind") {
            let other = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 200, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
            other.title = "Another message"
            other.contentView = NSStackView(views: [button("Reply", "reply-behind"), button("Archive", "archive-behind")])
            other.orderBack(nil)
            behind = other
        }
        if CommandLine.arguments.contains("--page") { PageApp.show(CommandLine.arguments.contains("--page-on")) }
        print("ready")
    }

    private func menu() -> NSMenu {
        let (bar, app, history) = (NSMenu(), NSMenuItem(), NSMenuItem())
        app.submenu = NSMenu(title: "Fixture")
        let menu = NSMenu(title: "History")
        menu.addItem(withTitle: "Zurück", action: #selector(goBack), keyEquivalent: "[").target = self
        menu.addItem(withTitle: "Vorwärts", action: #selector(goForward), keyEquivalent: "]").target = self
        history.submenu = menu
        bar.items = [app, history]
        return bar
    }

    @objc private func goBack() {
        wentBack = true
        print("Went back")
    }
    @objc private func goForward() { print("Went forward") }
    func validateMenuItem(_ item: NSMenuItem) -> Bool { item.action != #selector(goForward) || wentBack }

    private func argument(_ name: String) -> String? { CommandLine.arguments.firstIndex(of: name).map { CommandLine.arguments[$0 + 1] } }

    /// A word as a picture, the way many toolbars draw theirs.
    private func picture(_ word: String, on button: NSButton, label: String? = nil) -> NSButton {
        let text = NSAttributedString(string: word, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor])
        button.image = NSImage(size: text.size(), flipped: false) {
            text.draw(in: $0)
            return true
        }
        button.imagePosition = .imageOnly
        if let label { button.setAccessibilityLabel(label) }
        return button
    }

    /// Named after an invoice, with a button in its middle that deletes it.
    private func card() -> NSView {
        let card = NSStackView(views: [button("Delete", "delete-card")])
        card.edgeInsets = NSEdgeInsets(top: 10, left: 40, bottom: 10, right: 40)
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.image)
        card.setAccessibilityLabel("Invoice")
        return card
    }

    /// A group with a name, around something that has none.
    private func options() -> NSView {
        let group = NSStackView(views: [Pad("Hidden")])
        group.edgeInsets = NSEdgeInsets(top: 0, left: 40, bottom: 0, right: 40)
        group.setAccessibilityElement(true)
        group.setAccessibilityRole(.group)
        group.setAccessibilityLabel("Options")
        return group
    }

    /// Its last words are far from its first.
    private func notice() -> NSView {
        let label = NSTextField(wrappingLabelWithString: String(repeating: "All is well so far. ", count: 10) + "Payment failed.")
        label.preferredMaxLayoutWidth = 240
        return label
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
        scroll.heightAnchor.constraint(equalToConstant: CommandLine.arguments.contains("--tall") ? 420 : 160).isActive = true
        scroll.widthAnchor.constraint(equalToConstant: 260).isActive = true
        let pause = argument("--slow").flatMap(UInt32.init) ?? 1500
        let slow = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, 0) { _, _ in usleep(pause) }
        CFRunLoopAddObserver(CFRunLoopGetMain(), slow, .commonModes)
        return scroll
    }

    func numberOfRows(in _: NSTableView) -> Int { rows }
    func tableView(_: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        NSTextField(labelWithString: "\(column?.title ?? "") \(row + 1)")
    }

    func tableViewSelectionDidChange(_ note: Notification) {
        if let row = (note.object as? NSTableView)?.selectedRow, row >= 0 { status.stringValue = "Selected \(row + 1)" }
    }

    private func button(_ title: String, _ id: String, _ action: Selector = #selector(pressed)) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.setAccessibilityIdentifier(id)
        return button
    }

    @objc private func pressed(_ sender: NSButton) {
        status.stringValue = "Pressed \(sender.accessibilityIdentifier())"
        print(status.stringValue)
    }

    /// It takes a moment before anything shows, and then another.
    @objc private func load(_: NSButton) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [status] in status.stringValue = "Loading…" }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.15) { [status] in status.stringValue = "Loaded" }
    }

    @objc private func ask(_: NSButton) {
        let alert = NSAlert()
        alert.messageText = "Sheet"
        alert.addButton(withTitle: "Close it")
        alert.beginSheetModal(for: window)
    }

    /// Its result takes a moment, as on a slow server.
    @objc private func save(_: NSButton) {
        status.stringValue = "Saving…"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [status] in status.stringValue = "Saved" }
    }
}

/// Drawn by hand and unknown to accessibility, so only a click by position reaches it. With a role it is known, but still
/// has no press action.
final class Pad: NSView {
    private var clicks = 0
    private let name: String

    init(_ name: String, role: NSAccessibility.Role? = nil) {
        self.name = name
        super.init(frame: .zero)
        guard let role else { return }
        setAccessibilityElement(true)
        setAccessibilityRole(role)
        setAccessibilityLabel(name)
    }
    required init?(coder _: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: 60, height: 24) }
    override func draw(_: NSRect) {
        NSColor.systemGray.setFill()
        bounds.fill()
    }
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
    override func mouseDown(with _: NSEvent) {
        clicks += 1
        print("\(name) \(clicks)")
    }
}

/// A receipt that deletes everything when it is clicked, as cards in web apps can.
final class Wipe: NSStackView {
    init() {
        super.init(frame: .zero)
        addArrangedSubview(NSTextField(labelWithString: "Receipt"))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Delete all")
    }
    required init?(coder _: NSCoder) { nil }
    override func accessibilityPerformPress() -> Bool {
        print("Wiped")
        return true
    }
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseDown(with _: NSEvent) { print("Wiped") }
}

/// Listens to the setting that Electron made for programs like skymac, and describes its page while it is on.
final class PageApp: NSApplication {
    static let page = NSView()
    private static let message = NSTextField(string: "")
    /// Only used on the main thread, where accessibility calls come in.
    nonisolated(unsafe) private static var isOn = false
    /// The message has the cursor, but nobody hears of it while the page is off.
    nonisolated(unsafe) private static var focus: Any?
    nonisolated private static let setting = NSAccessibility.Attribute(rawValue: "AXManualAccessibility")

    static func build() {
        page.setAccessibilityElement(true)
        page.setAccessibilityRole(NSAccessibility.Role(rawValue: "AXWebArea"))
        page.setAccessibilityLabel("Chat")
        page.widthAnchor.constraint(equalToConstant: 200).isActive = true
        page.heightAnchor.constraint(equalToConstant: 60).isActive = true
        message.placeholderString = "Message"
        message.frame = NSRect(x: 0, y: 30, width: 180, height: 24)
    }

    @available(macOS, deprecated: 10.10)
    override func accessibilityAttributeValue(_ attribute: NSAccessibility.Attribute) -> Any? {
        switch attribute {
        case Self.setting: Self.isOn
        case .focusedUIElement: Self.focus
        default: super.accessibilityAttributeValue(attribute)
        }
    }

    /// The old way in, which Electron uses too. The new one has no place for a setting of one's own.
    @available(macOS, deprecated: 10.10)
    override func accessibilitySetValue(_ value: Any?, forAttribute attribute: NSAccessibility.Attribute) {
        guard attribute == Self.setting, let isOn = value as? Bool else { return super.accessibilitySetValue(value, forAttribute: attribute) }
        print("page \(isOn ? "on" : "off")")
        Self.isOn = isOn
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { Self.show(isOn) }
    }

    static func show(_ isOn: Bool) {
        Self.isOn = isOn
        let button = NSButton(title: "Reply", target: nil, action: nil)
        button.frame = NSRect(x: 0, y: 0, width: 80, height: 30)
        page.subviews.forEach { $0.removeFromSuperview() }
        let content = isOn && !CommandLine.arguments.contains("--page-never") ? [message, button] : []
        focus = content.isEmpty ? page : NSAccessibility.unignoredDescendant(of: message)
        content.forEach(page.addSubview)
        page.setAccessibilityChildren(content)
    }
}

let fixture = Fixture()
if CommandLine.arguments.contains("--page") {
    _ = PageApp.shared
    PageApp.build()
}
NSApplication.shared.delegate = fixture
NSApp.setActivationPolicy(.regular)
NSApp.run()
