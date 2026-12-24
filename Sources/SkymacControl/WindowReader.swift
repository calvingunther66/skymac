import AppKit
import FreefallClient
import FreefallCore

extension AXNode: @retroactive @unchecked Sendable {}

/// Runs accessibility calls away from the main thread. Each one waits for the other app, and
/// waiting on the main thread would freeze skymac's menu, panel and Stop.
func away<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { done in
        DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: work()) }
    }
}

/// Reads the controls of an app's windows that are in view, within a time limit.
///
/// It follows the rules of Freefall's `AXSearch` and `ElementReader`: the same roles, open
/// menus and dialogs first, and nothing but the role and place of a password field. Unlike
/// them it asks for all of a control's attributes in one call, leaves out rows that are
/// scrolled away, and stops when time is up. Mail with 2000 messages took them 55 s.
struct WindowReader {
    struct Item: @unchecked Sendable {
        var entry: ElementEntry<AXNode>
        /// The text inside a control that has no name of its own.
        var inside: [String] = []
        /// Its text is already part of the control around it.
        var isRepeated = false
    }

    struct Result: Sendable {
        var items: [Item] = []
        /// More than the limit.
        var isCut = false
        /// Some rows are scrolled out of view.
        var hasHidden = false
        /// The app answered too slowly to finish.
        var isLate = false
    }

    static let seconds = 3.0

    static func read(_ pid: pid_t, limit: Int, seconds: Double = seconds) async -> Result {
        let displays = Displays.all()
        return await away { read(pid, on: displays, limit: limit, seconds: seconds) }
    }

    // MARK: The walk

    private struct Visit {
        let node: AXNode
        /// Only what is in here can be seen.
        var clip: CGRect
        var ancestor = ""
        var dialog = ""
        var layer: String?
        /// Unnamed controls around it, which take its text as their name.
        var around: [Int] = []
        var isRoot = false
    }

    private static let actionable = AXNode.textRoles.union(AXNode.pressRoles).union(["AXCell", "AXRow", "AXSecureTextField"])
    private static let listed = actionable.union(["AXStaticText", "AXImage"])

    private static func read(_ pid: pid_t, on displays: [DisplayGeometry], limit: Int, seconds: Double) -> Result {
        let end = ContinuousClock.now + .seconds(seconds)
        var result = Result()
        var found: [Item] = []
        let root = AXNode.application(pid: pid)
        let windows = root.allWindows
        let onTop = Self.onTop(root, windows)
        var stack = (windows + onTop.reversed().map(\.node)).map { Visit(node: $0, clip: .infinite) }
        for (index, top) in onTop.reversed().enumerated() {
            stack[windows.count + index].layer = top.layer
            stack[windows.count + index].dialog = ElementContext.inheritedDialogText(top.node)
            stack[windows.count + index].isRoot = true
        }
        var seen = 0
        while var visit = stack.popLast() {
            guard ContinuousClock.now < end else {
                result.isLate = true
                break
            }
            guard seen < 4000, found.count < limit * 3 else {
                result.isCut = true
                break
            }
            seen += 1
            let node = visit.node
            if !visit.isRoot, onTop.contains(where: { CFEqual($0.node.element, node.element) }) { continue }
            let about = Attributes(node, Attributes.basic)
            let (role, subrole, frame) = (about.string(kAXRoleAttribute), about.string(kAXSubroleAttribute), about.frame)
            let hasSize = frame.map { $0.width > 1 && $0.height > 1 } ?? false
            let layer = ElementContext.layer(role: role, subrole: subrole)
            // What opens on top may reach past the window it belongs to.
            if layer != nil || role == "AXWindow" { visit.clip = frame ?? visit.clip }
            if hasSize, let frame, !frame.intersects(visit.clip) {
                result.hasHidden = true
                continue
            }
            let isOnDisplay = frame.map { frame in displays.contains { $0.contains(frame.minX, frame.minY) } } ?? false
            let (title, label) = (about.string(kAXTitleAttribute), about.string(kAXDescriptionAttribute))
            let id = about.string(kAXIdentifierAttribute)

            func add(_ info: AXElementInfo, placeholder: String, in frame: CGRect) {
                let snapshot = ElementSnapshot(
                    role: role, name: [title, label, placeholder, id].joined(separator: "\u{1F}"),
                    frame: [frame.minX, frame.minY, frame.width, frame.height], enabled: about.isEnabled, pid: pid)
                found.append(Item(entry: ElementEntry(info: info, actionable: actionable.contains(info.role), snapshot: snapshot, ref: node)))
            }
            func info(_ role: String, _ frame: CGRect) -> AXElementInfo {
                AXElementInfo(role: role, x: Int(frame.minX), y: Int(frame.minY), w: Int(frame.width), h: Int(frame.height))
            }

            if ElementContext.isSecure(role: role, subrole: subrole) {
                if hasSize, isOnDisplay, let frame {
                    add(info("AXSecureTextField", frame), placeholder: node.string("AXPlaceholderValue") ?? "", in: frame)
                }
                continue
            }
            visit.layer = layer ?? visit.layer
            if listed.contains(role), hasSize, isOnDisplay, let frame {
                let more = Attributes(node, Attributes.further)
                let (placeholder, help) = (more.string("AXPlaceholderValue"), String(more.string(kAXHelpAttribute).prefix(ElementContext.nameLimit)))
                let value = String(more.string(kAXValueAttribute).prefix(120))
                let isUnnamed = [title, label, placeholder, help].allSatisfy(\.isEmpty)
                if !isUnnamed || !id.isEmpty || !value.isEmpty
                    || ElementContext.listsUnnamed(pressable: AXNode.pressRoles.contains(role), help: help, ancestor: visit.ancestor)
                {
                    // A search field may take Return without a question.
                    var info = info(role == "AXTextField" && subrole == "AXSearchField" ? "AXSearchField" : role, frame)
                    func text(_ text: String) -> String? { text.isEmpty ? nil : text }
                    (info.title, info.label, info.placeholder, info.help) = (text(title), text(label), text(placeholder), text(help))
                    (info.id, info.value, info.dialog, info.layer) = (text(id), text(value), text(visit.dialog), visit.layer)
                    if isUnnamed, id.isEmpty { info.ancestor = text(visit.ancestor) }
                    add(info, placeholder: placeholder, in: frame)
                    if role == "AXStaticText" {
                        let words = value.isEmpty ? title.isEmpty ? label : title : value
                        for owner in visit.around where !words.isEmpty && found[owner].inside.count < 6 {
                            found[owner].inside.append(words)
                            found[found.count - 1].isRepeated = true
                        }
                    } else if isUnnamed, actionable.contains(role), !AXNode.textRoles.contains(role) {
                        visit.around.append(found.count - 1)
                    }
                }
            }
            guard !AXNode.textRoles.contains(role) else { continue }
            let own = title.isEmpty ? label : title
            visit.ancestor = ElementContext.ancestor(role: role, ownName: own, inherited: visit.ancestor)
            if ElementContext.isDialog(role: role, subrole: subrole, title: own) { visit.dialog = ElementContext.dialogText(of: node, title: own) }
            if role == "AXScrollArea", hasSize, let frame { visit.clip = visit.clip.intersection(frame) }
            let (children, isPart) = inView(node, role: role)
            if isPart { result.hasHidden = true }
            stack += children.reversed().map {
                Visit(node: $0, clip: visit.clip, ancestor: visit.ancestor, dialog: visit.dialog, layer: visit.layer, around: visit.around)
            }
        }
        // The order is the one Freefall's table has: what is on top first, then controls, then text.
        // Each entry carries its place in `found` through the sort, in a field that the sort does not use.
        let (ordered, isCut) = ElementOrdering.numbered(found.enumerated().map { index, item in
            var entry = item.entry
            entry.info.w = index
            return entry
        }, limit: limit)
        result.items = ordered.map { entry in
            var item = found[entry.info.w]
            item.entry.info.enabled = entry.info.enabled
            return item
        }
        result.isCut = result.isCut || isCut
        return result
    }

    /// The children to look at. A long list can say which of its rows are in view.
    private static func inView(_ node: AXNode, role: String) -> (nodes: [AXNode], isPart: Bool) {
        let all = node.children
        guard all.count > 50 else { return (all, false) }
        for name in [kAXVisibleRowsAttribute, kAXVisibleChildrenAttribute] {
            guard let some = node.attr(name) as? [AXUIElement], !some.isEmpty, some.count < all.count else { continue }
            var nodes = some.map(AXNode.init)
            if let header = node.attr(kAXHeaderAttribute), CFGetTypeID(header) == AXUIElementGetTypeID() {
                nodes.insert(AXNode(header as! AXUIElement), at: 0)
            }
            return (nodes, true)
        }
        return (all, false)
    }

    /// Open menus, popovers, sheets and dialogs, found without a walk.
    private static func onTop(_ root: AXNode, _ windows: [AXNode]) -> [(node: AXNode, layer: String)] {
        var found: [(node: AXNode, layer: String)] = []
        func add(_ node: AXNode) {
            guard let layer = ElementContext.layer(role: node.role, subrole: node.subrole), let frame = node.frame, frame.width > 1, frame.height > 1,
                !found.contains(where: { CFEqual($0.node.element, node.element) })
            else { return }
            found.append((node, layer))
        }
        root.children.forEach(add)
        for window in windows {
            add(window)
            window.children.forEach(add)
        }
        if let bar = root.attr(kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() {
            for item in AXNode(bar as! AXUIElement).children where (item.attr(kAXSelectedAttribute) as? Bool) == true { item.children.forEach(add) }
        }
        var next = root.focused
        for _ in 0..<16 {
            guard let node = next, !["AXApplication", "AXWindow"].contains(node.role) else { break }
            if ElementContext.layer(role: node.role, subrole: node.subrole) != nil {
                add(node)
                break
            }
            next = node.parent
        }
        return found
    }
}

/// Several attributes of one control, read in one call to its app.
private struct Attributes {
    /// Safe for any control, a password field too.
    static let basic = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute, kAXEnabledAttribute,
        kAXPositionAttribute, kAXSizeAttribute,
    ]
    /// Never for a password field.
    static let further = ["AXPlaceholderValue", kAXHelpAttribute, kAXValueAttribute]

    private var values: [String: CFTypeRef] = [:]

    init(_ node: AXNode, _ names: [String]) {
        var array: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(node.element, names as CFArray, [], &array) == .success,
            let found = array as? [CFTypeRef], found.count == names.count
        else { return }
        // One that is missing comes back as an error value.
        for (name, value) in zip(names, found) where CFGetTypeID(value) != AXValueGetTypeID() || AXValueGetType(value as! AXValue) != .axError {
            values[name] = value
        }
    }

    func string(_ name: String) -> String {
        if let text = values[name] as? String { return text }
        return (values[name] as? NSNumber)?.stringValue ?? ""
    }

    var isEnabled: Bool { (values[kAXEnabledAttribute] as? Bool) ?? true }

    var frame: CGRect? {
        guard let place = values[kAXPositionAttribute], let extent = values[kAXSizeAttribute], CFGetTypeID(place) == AXValueGetTypeID(),
            CFGetTypeID(extent) == AXValueGetTypeID()
        else { return nil }
        var (point, size) = (CGPoint.zero, CGSize.zero)
        AXValueGetValue(place as! AXValue, .cgPoint, &point)
        AXValueGetValue(extent as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }
}
