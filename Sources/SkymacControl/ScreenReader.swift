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

    func element(_ id: String) -> Known? { known[id] }

    /// One line per control: id, role, name, value and state.
    func read(_ app: NSRunningApplication, limit: Int) async -> Reading {
        let result = await WindowReader.read(app.processIdentifier, limit: limit)
        if known.count > 3000 { (ids, known) = ([:], [:]) }
        var lines: [String] = []
        for item in result.items {
            let entry = item.entry
            let key = Key(node: entry.ref)
            let id = ids[key] ?? "e\(next)"
            if ids[key] == nil {
                ids[key] = id
                next += 1
            }
            known[id] = Known(id: id, node: entry.ref, snapshot: entry.snapshot)
            if let line = Self.line(id, item) { lines.append(line) }
        }
        return Reading(lines: lines, isCut: result.isCut, hasHidden: result.hasHidden, isLate: result.isLate)
    }

    private static func line(_ id: String, _ item: WindowReader.Item) -> String? {
        guard !item.isRepeated else { return nil }
        let info = item.entry.info
        let secure = info.role == "AXSecureTextField"
        var names = [info.title, info.label, info.placeholder, info.help].compactMap(\.self).filter { !$0.isEmpty }
        if names.isEmpty, !item.inside.isEmpty { names = [item.inside.joined(separator: " ")] }
        let value = secure ? nil : info.value.flatMap { $0.isEmpty || names.contains($0) ? nil : $0 }
        guard item.entry.actionable || value != nil || !names.isEmpty else { return nil }
        let role = info.role.replacingOccurrences(of: "AX", with: "").lowercased()
        var line = "\(id) \(secure ? "password field" : role)"
        if let name = names.first { line += " \(quote(name, 120))" }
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
        var names = own(node)
        if names.isEmpty, !node.isText { names = inner(node) }
        var dialog: String?
        var web = false
        var up = node.parent
        for _ in 0..<40 {
            guard let parent = up else { break }
            if parent.role == "AXWebArea" { web = true }
            if dialog == nil, parent.role == "AXSheet" || ["AXDialog", "AXSystemDialog"].contains(parent.subrole) {
                dialog = ([parent.title] + texts(in: parent, nodes: 80)).filter { !$0.isEmpty }.joined(separator: " ")
            }
            if parent.role == "AXWindow" || parent.role == "AXApplication" { break }
            up = parent.parent
        }
        return ActionTarget(
            role: node.role, names: names, identifier: node.identifier, dialog: dialog, isSecure: node.isSecure, isInWebPage: web)
    }

    private static func own(_ node: AXNode) -> [String] {
        var names = [node.title, node.label, node.string("AXPlaceholderValue") ?? "", node.string("AXHelp") ?? ""]
        if node.role == "AXStaticText" { names.append(node.value ?? "") }
        // Many fields are named by a separate label.
        if let label = node.attr("AXTitleUIElement"), CFGetTypeID(label) == AXUIElementGetTypeID() {
            let label = AXNode(label as! AXUIElement)
            names += [label.title, label.value ?? ""]
        }
        return names.filter { !$0.isEmpty }
    }

    private static func inner(_ node: AXNode) -> [String] {
        let words = texts(in: node, nodes: 40).prefix(6).joined(separator: " ")
        return words.isEmpty ? [] : [words]
    }

    private static func texts(in node: AXNode, nodes: Int) -> [String] {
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
