import AppKit
import FreefallClient
import FreefallCore
import SkymacCore

/// A window of an app, as Accessibility gives it. A test makes its own.
struct Pane {
    /// The window server's number. 0 if it cannot be told, and then it never counts as having the focus.
    var number: CGWindowID
    var title = ""
    var node: AXNode?

    /// What the card and the reply call it. A title is what runs there or what is open, so the log does not get it.
    var name: String {
        let title = Drawn.line(title, limit: 80)
        return title.isEmpty ? "a window without a title" : "the window “\(title)”"
    }

    @MainActor init(_ node: AXNode) { (number, title, self.node) = (Terminals.number(of: node) ?? 0, node.title, node) }
    init(number: CGWindowID, title: String) { (self.number, self.title) = (number, title) }
}

/// Which window keys and text go to, where an app has several. A Claude can run in one of a terminal's, and typing there
/// answers its questions.
extension Hands {
    static let claudeThere = "a Claude runs in that window, and nothing is typed or pasted there"

    /// The standard windows that are not minimised.
    static func standardWindows(of app: NSRunningApplication) -> [Pane] {
        AXNode.application(pid: app.processIdentifier).windows
            .filter { $0.subrole == kAXStandardWindowSubrole && $0.attr(kAXMinimizedAttribute) as? Bool != true }
            .map { Pane($0) }
    }

    /// Command-N: it goes to no window, so none can be mistaken.
    static func opensAWindow(_ action: Action) -> Bool {
        guard case .keys(let keys) = action else { return false }
        return Set(keys.flatMap { Keys.parseCombo($0) ?? [$0] }) == ["cmd", "n"]
    }

    func hasFocus(_ pane: Pane, in app: NSRunningApplication) -> Bool { pane.number != 0 && focusedPane(app)?.number == pane.number }

    /// Surely: its title says so, or a program on its terminal does. Only Terminal tells which terminal a window shows.
    func runsClaude(_ pane: Pane, in app: NSRunningApplication) -> Bool {
        pane.title.lowercased().contains("claude") || programs(app, pane)?.contains { Terminals.isClaude($0.name, words: $0.words) } == true
    }

    /// Why a step that does not say where it goes is refused in a terminal with several windows. Nil if it may go on.
    func unnamed(_ step: Step, in app: NSRunningApplication, for request: String?) -> String? {
        switch step {
        case .type(_, nil, _): break
        case .keys:
            // Keys name no field. They go where this request typed last, and nowhere else.
            if let typed = typedInto, typed.request == request, focusedPane(app)?.number == typed.window { return nil }
        default: return nil
        }
        guard windows(app).count > 1 else { return nil }
        let fields = shownFields(app)
        let how = fields.isEmpty ? "Look first, then name the field with into." : "Name the field with into: \(fields.joined(separator: ", "))."
        if case .keys = step { return "this terminal has several windows, so keys go only to the window of the field that you typed into last, while it has the focus. Type into a field first. \(how)" }
        return "this terminal has several windows, so nothing was typed. \(how)"
    }

    /// The text fields of the last look at that app, with their windows.
    func textFields(of app: NSRunningApplication) -> [String] {
        guard reader.latest.pid == app.processIdentifier else { return [] }
        return reader.latest.controls.filter { ActionTarget(role: $0.role, names: []).isText }.prefix(20).map { control in
            let pane = reader.element(control.id).flatMap { paneAround(.control($0.node, .null)) }
            return control.id + (pane.map { " in \($0.name)" } ?? "")
        }
    }

    /// Makes a window behind the main one of its app, which stays where it is among the apps. Nil once it has the focus,
    /// and otherwise why nothing is typed. Never while the person is typing or uses that app, and never on a hidden display. In an
    /// app that is never shown it is not in anyone's way: its windows stay off the screen.
    func bringForward(_ pane: Pane, in app: NSRunningApplication, away: Bool, for request: String?) async throws(HandsError) -> String? {
        let no = "the window is behind another one"
        let unseen = away && isNeverShown(app.processIdentifier)
        if away, !unseen { return "\(no), and no window is changed out of sight. Nothing was typed." }
        if !unseen, try await waitForPerson(in: app, for: request) != nil { return "\(no), and the person is using that app. Nothing was typed. Wait a little." }
        try check(request)
        // Nothing waits between this and the change.
        if !unseen, isInUse(app) || isTyping() { return "\(no), and the person is typing. Nothing was typed. Wait a little." }
        if unseen { raise(pane) } else { makeMain(pane) }
        for _ in 0..<25 {
            if hasFocus(pane, in: app) { return nil }
            try await pause(0.02, for: request)
        }
        return "that window did not get the focus, so nothing was typed. Look again."
    }

    /// The step in words, with the window that it goes to.
    static func says(_ action: Action, _ says: String, in pane: Pane) -> String {
        switch action {
        case .type(let text): "type “\(text.count > 200 ? text.prefix(200) + "…" : text[...])” in \(pane.name)"
        case .keys(let keys): "press \(keys.joined(separator: "+")) in \(pane.name)"
        default: "\(says) in \(pane.name)"
        }
    }
}
