import AppKit
import FreefallClient
import FreefallCore
import SkymacCore

/// What a brain is shown of an app.
public struct Reading: Sendable {
    public var lines: [String]
    /// There are more controls than the limit.
    public var isCut = false
    /// Part of a list is scrolled out of view.
    public var hasHidden = false
    /// The app was too slow to read all of it.
    public var isLate = false
    /// The app shows web pages, and this one is empty or did not come in time.
    public var isPageMissing = false
    /// Something in view may not have been read. See `WindowReader.Result`.
    var hasUnread = false
    var hasWindow = false
    var hasPage = false
    public internal(set) var controls: [Control] = []
    /// The window in front, in global points, and its title.
    public internal(set) var window = CGRect.zero
    public internal(set) var title = ""

    /// Nothing of it was left out, so that it can be trusted to show every control there is.
    public var isWhole: Bool { !isCut && !isLate && !isPageMissing && !hasUnread }

    /// A control as it was read.
    public struct Control: Sendable {
        public let id: String
        /// Where it is in `lines`.
        public let line: Int?
        public let role: String
        public let isActionable: Bool
        public let names: [String]
        /// Never of a password field.
        public let value: String?
        public let frame: CGRect
        public var isEnabled = true
        /// "sheet", "menu" and so on, if it lies on top.
        public var layer: String?
        /// Enabled, and a press fits it.
        public var isPressable: Bool { isActionable && isEnabled && AXNode.pressRoles.contains(role) }
        /// The role in words, as `lines` has it.
        public var kind: String {
            let kind = role.replacingOccurrences(of: "AX", with: "").lowercased()
            return kind == "securetextfield" ? "password field" : kind
        }
        /// It is in the list, takes a press, and its line does not say what it is. A value such as "Red" does, and the 1 of a checkbox does not.
        var isUnnamed: Bool { names.isEmpty && line != nil && AXNode.pressRoles.contains(role) && value?.contains(where: \.isLetter) != true }
    }
}

/// What should be on the screen after a step. It is read there, and kept nowhere else.
public struct Expected: Equatable, Sendable {
    public let text: String?
    /// What should no longer be there.
    public let gone: String?

    public init(text: String?, gone: String?) { (self.text, self.gone) = (text, gone) }

    /// Upper and lower case, accents and line breaks make no difference.
    func isMet(by sight: ScreenReader.Sight) -> Bool {
        func shows(_ text: String) -> Bool { sight.texts.contains { Self.flat($0).localizedStandardContains(Self.flat(text)) } }
        if let text, !shows(text) { return false }
        // In a part of the window, what is missing may only not have been read.
        if let gone, !sight.isWhole || shows(gone) { return false }
        return true
    }

    private static func flat(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}

/// Reads one app's window and gives each control an id that stays the same while the
/// control does.
@MainActor
final class ScreenReader {
    struct Known {
        let id: String
        let node: AXNode
        var snapshot: ElementSnapshot
    }

    private struct Key: Hashable {
        let node: AXNode
        static func == (a: Key, b: Key) -> Bool { CFEqual(a.node.element, b.node.element) }
        func hash(into hasher: inout Hasher) { hasher.combine(CFHash(node.element)) }
    }

    private var ids: [Key: String] = [:]
    private var known: [String: Known] = [:]
    private var next = 1
    /// Which controls the last look found, and in which app.
    private(set) var latest: (pid: pid_t, controls: [Reading.Control]) = (0, [])
    /// Words that a picture showed on a control, and that speak of a risk. Only for the running request.
    private var drawn: [Key: String] = [:]

    /// Nil if its names say so too.
    func drawn(on node: AXNode, _ target: ActionTarget?) -> String? {
        guard let text = drawn[Key(node: node)], let target, Gate.risk(drawn: text, on: target.role, named: target.names) != nil else { return nil }
        return text
    }

    /// A later reading can miss a word or fail. So one without a risk takes nothing away, or it would remove a question.
    func keep(_ text: String, on node: AXNode, role: String) {
        if Gate.risk(drawn: text, on: role, named: []) != nil { drawn[Key(node: node)] = text }
    }

    func forgetDrawn() { drawn = [:] }

    func element(_ id: String) -> Known? { known[id] }

    /// The id of a control that was found in another way than by a look.
    func know(_ node: AXNode, _ snapshot: ElementSnapshot) -> String {
        let key = Key(node: node)
        let id = ids[key] ?? "e\(next)"
        if ids[key] == nil {
            ids[key] = id
            next += 1
        }
        known[id] = Known(id: id, node: node, snapshot: snapshot)
        return id
    }

    /// One line per control: id, role, name, value and state. `inFront`: only of the window in front, but all of it.
    /// `hidesSecrets`: of a password manager, no value and no text is shown, only what its controls are called.
    func read(_ app: NSRunningApplication, limit: Int, seconds: Double = WindowReader.seconds, inFront: Bool = false, hidesSecrets: Bool = false) async -> Reading {
        let result = await WindowReader.read(app.processIdentifier, limit: limit, seconds: seconds, all: inFront, inFront: inFront)
        if known.count > 3000 { (ids, known) = ([:], [:]) }
        var lines: [String] = []
        var controls: [Reading.Control] = []
        for var item in result.items {
            if hidesSecrets {
                // Any text there can be a password that was just shown.
                if item.entry.info.role == "AXStaticText" { continue }
                (item.inside, item.entry.info.value) = ([], nil)
            }
            let entry = item.entry
            let id = know(entry.ref, entry.snapshot)
            let line = Self.line(id, item)
            if let line { lines.append(line) }
            let (frame, words) = (entry.snapshot.frame, Self.words(item))
            controls.append(Reading.Control(
                id: id, line: line == nil ? nil : lines.count - 1, role: entry.info.role, isActionable: entry.actionable, names: words?.names ?? [], value: words?.value,
                frame: CGRect(x: frame[0], y: frame[1], width: frame[2], height: frame[3]), isEnabled: entry.snapshot.enabled, layer: entry.info.layer))
        }
        latest = (app.processIdentifier, controls)
        return Reading(
            lines: lines, isCut: result.isCut, hasHidden: result.hasHidden, isLate: result.isLate, hasUnread: result.hasUnread, hasWindow: result.hasWindow, hasPage: result.hasPage,
            controls: controls, window: result.window, title: result.title)
    }

    /// The names and values that `read` would show, and the titles of the windows, without ids and kinds of control.
    struct Sight: Sendable {
        var texts: [String]
        /// All that is in view was read.
        var isWhole: Bool
        var hasPage = false
    }

    /// `all`: see `WindowReader.read`.
    static func glance(_ pid: pid_t, seconds: Double, all: Bool) async -> Sight {
        let result = await WindowReader.read(pid, limit: 1300, seconds: min(seconds, WindowReader.seconds), all: all, longest: .max)
        let titles = await away { AXNode.application(pid: pid).windows.map(\.title) }
        let texts = result.items.compactMap(words).flatMap { [$0.names.first, $0.value].compactMap(\.self) }
        return Sight(texts: titles + texts, isWhole: result.isWhole, hasPage: result.hasPage)
    }

    /// What is shown of a control. Of a password field that is never its value.
    private static func words(_ item: WindowReader.Item) -> (names: [String], value: String?)? {
        guard !item.isRepeated else { return nil }
        let info = item.entry.info
        var names = [info.title, info.label, info.placeholder, info.help].compactMap(\.self).filter { !$0.isEmpty }
        if names.isEmpty, !item.inside.isEmpty { names = [item.inside.joined(separator: " ")] }
        let value = info.role == "AXSecureTextField" ? nil : info.value.flatMap { $0.isEmpty || names.contains($0) ? nil : $0 }
        return (names, value)
    }

    private static func line(_ id: String, _ item: WindowReader.Item) -> String? {
        guard let (names, value) = words(item) else { return nil }
        let name = names.first
        let info = item.entry.info
        guard item.entry.actionable || value != nil || name != nil else { return nil }
        let role = info.role.replacingOccurrences(of: "AX", with: "").lowercased()
        var line = "\(id) \(role == "securetextfield" ? "password field" : role)"
        if let name { line += " \(quote(name, 120))" }
        if let value { line += " = \(quote(value, 300))" }
        if info.enabled == false { line += " (disabled)" }
        if let layer = info.layer { line += " [\(layer)]" }
        return line
    }

    private static func quote(_ text: String, _ limit: Int) -> String {
        let flat = text.replacing(/\s+/, with: " ")
        return "\"" + (flat.count > limit ? flat.prefix(limit) + "…" : flat).replacing("\"", with: "'") + "\""
    }

    // MARK: What the gate is told

    /// Read again at the moment of use, with the text inside it and around it.
    static func target(_ node: AXNode) -> ActionTarget {
        let names = names(of: node)
        var dialog: String?
        var around: [String] = []
        let ownRole = node.role
        // The page itself has the focus when none of its fields does.
        var web = ownRole == "AXWebArea"
        var isAtTop = ["AXWindow", "AXApplication"].contains(ownRole)
        var up = isAtTop ? nil : node.parent
        var depth = 0
        // Pages nest deeply.
        while let parent = up, depth < 200 {
            depth += 1
            let role = parent.role
            if role == "AXWebArea" { web = true }
            if role == "AXGroup", !web, depth <= 12 { around += [parent.title, parent.label].filter { !$0.isEmpty } }
            // A page's own dialogs too.
            if dialog == nil, ElementContext.isDialog(role: role, subrole: subrole(of: parent), title: "") {
                dialog = ([parent.title] + texts(in: parent, nodes: 80)).filter { !$0.isEmpty }.joined(separator: " ")
            }
            isAtTop = role == "AXWindow" || role == "AXApplication"
            up = isAtTop ? nil : parent.parent
        }
        // If the way up was not read to its end, it counts as in a page, which can only add a question.
        web = web || !isAtTop
        // Chromium does not say which of its groups take a click. Other apps do.
        return ActionTarget(
            role: ownRole, names: names, identifier: node.identifier, dialog: dialog, around: web && !node.isPressable && !node.isText ? around : [],
            isSecure: node.isSecure, isInWebPage: web)
    }

    /// While an app is hidden, macOS says of each of its windows that it is a dialog. One that can be minimised and holds nothing
    /// else up is an ordinary window. An alert or a sheet is not, and stays what it is.
    nonisolated static func subrole(of node: AXNode, role: String? = nil, says: String? = nil) -> String {
        let says = says ?? node.subrole
        guard says == "AXDialog", (role ?? node.role) == "AXWindow", node.attr(kAXMinimizeButtonAttribute) != nil, node.attr(kAXModalAttribute) as? Bool == false else { return says }
        var pid: pid_t = 0
        guard AXUIElementGetPid(node.element, &pid) == .success, AXNode.application(pid: pid).attr(kAXHiddenAttribute) as? Bool == true else { return says }
        return "AXStandardWindow"
    }

    /// What a person can call it.
    nonisolated static func names(of node: AXNode) -> [String] {
        let names = own(node)
        return names.isEmpty && !node.isText ? inner(node) : names
    }

    nonisolated private static func own(_ node: AXNode) -> [String] {
        var names = [node.title, node.label, node.string("AXPlaceholderValue") ?? "", node.string("AXHelp") ?? ""]
        if node.role == "AXStaticText" { names.append(node.value ?? "") }
        // Many fields are named by a separate label.
        if let label = node.attr("AXTitleUIElement"), CFGetTypeID(label) == AXUIElementGetTypeID() {
            let label = AXNode(label as! AXUIElement)
            names += [label.title, label.value ?? ""]
        }
        return names.filter { !$0.isEmpty }
    }

    nonisolated private static func inner(_ node: AXNode) -> [String] {
        let words = texts(in: node, nodes: 40).prefix(6).joined(separator: " ")
        return words.isEmpty ? [] : [words]
    }

    nonisolated private static func texts(in node: AXNode, nodes: Int) -> [String] {
        var queue = node.children
        var found: [String] = []
        var left = nodes
        while left > 0, !queue.isEmpty {
            left -= 1
            let next = queue.removeFirst()
            if next.isText { continue }
            let text = next.role == "AXStaticText" ? next.value ?? next.title : next.title.isEmpty ? next.label : next.title
            if !text.isEmpty { found.append(text) }
            queue += next.children
        }
        return found
    }

    /// One pixel per backing pixel, so a click is placed to within half a point.
    static func pixels(of display: DisplayGeometry) -> Mapping {
        Displays.mapping(for: display, maxEdge: Int(max(display.widthPt, display.heightPt) * display.scale))
    }
}
