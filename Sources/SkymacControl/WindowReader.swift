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
        /// The window in front, for the owner's models: where it is and what it is called.
        var window = CGRect.zero
        var title = ""
        /// Some rows are scrolled out of view.
        var hasHidden = false
        /// The app answered too slowly to finish.
        var isLate = false
        /// Something in view may not have been read: it changed meanwhile, or a long page had too much without a size.
        var hasUnread = false
        var isWhole: Bool { hasAnswered && !isLate && !isCut && !hasUnread }
        /// The app said which windows it has. If not, nothing can be said about what is missing.
        var hasAnswered = false
        var hasWindow = false
        /// A web page with something in it.
        var hasPage = false
    }

    static let seconds = 3.0

    /// `all`: for whoever has to know what is not there. It looks at everything without a size too, as long as there is time.
    /// `inFront`: only the window in front and what is open on top of it.
    /// `longest`: the most letters of a value.
    static func read(_ pid: pid_t, limit: Int, seconds: Double = seconds, all: Bool = false, inFront: Bool = false, longest: Int = 120) async -> Result {
        let displays = Displays.all()
        return await away { read(pid, on: displays, limit: limit, seconds: seconds, all: all, inFront: inFront, longest: longest) }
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
        var isInPage = false
        /// Without a size in a page. What has one goes first.
        var isPutOff = false
    }

    private static let actionable = AXNode.textRoles.union(AXNode.pressRoles).union(["AXCell", "AXRow", "AXSecureTextField"])
    private static let listed = actionable.union(["AXStaticText", "AXImage"])

    private static func read(_ pid: pid_t, on displays: [DisplayGeometry], limit: Int, seconds: Double, all: Bool, inFront: Bool, longest: Int) -> Result {
        let end = ContinuousClock.now + .seconds(seconds)
        var result = Result()
        var found: [Item] = []
        let root = AXNode.application(pid: pid)
        let windows = inFront ? front(root).map { [$0] } ?? [] : root.allWindows
        result.hasWindow = !windows.isEmpty
        // Where the window in front is and its name come with the walk, so that they cost no further round trip.
        let main = inFront ? windows.first : front(root)
        result.hasAnswered = result.hasWindow || root.attr(kAXWindowsAttribute) != nil
        let onTop = Self.onTop(root, windows, inFront: inFront, until: end)
        var stack = (windows + onTop.reversed().map(\.node)).map { Visit(node: $0, clip: .infinite) }
        for (index, top) in onTop.reversed().enumerated() {
            stack[windows.count + index].layer = top.layer
            stack[windows.count + index].dialog = ElementContext.inheritedDialogText(top.node)
            stack[windows.count + index].isRoot = true
        }
        var seen = 0
        // Chromium makes what is out of view 0 or 1 point high. An empty box around things in view can be so too, and is looked into last.
        var putOff: [Visit] = []
        var lookedInto = 0
        func nextVisit() -> Visit? {
            if let visit = stack.popLast() { return visit }
            guard !putOff.isEmpty else { return nil }
            if !all, lookedInto == 1000 {
                (result.hasHidden, result.hasUnread) = (true, true)
                return nil
            }
            lookedInto += 1
            // From the end of the page, where many sites put their dialogs.
            return putOff.popLast()
        }
        /// An app that did not answer in time, or a control that is no longer there. Either can hide something.
        func note(_ error: AXError) {
            if error == .cannotComplete { result.isLate = true }
            if error == .invalidUIElement { result.hasUnread = true }
        }
        while var visit = nextVisit() {
            guard ContinuousClock.now < end else {
                result.isLate = true
                break
            }
            guard seen < 4000, found.count < limit * 3 else {
                result.isCut = true
                break
            }
            let node = visit.node
            if !visit.isRoot, onTop.contains(where: { CFEqual($0.node.element, node.element) }) { continue }
            let about = Attributes(node, Attributes.basic)
            note(about.error)
            let (role, frame) = (about.string(kAXRoleAttribute), about.frame)
            let subrole = ScreenReader.subrole(of: node, role: role, says: about.string(kAXSubroleAttribute))
            if let main, CFEqual(node.element, main.element) { (result.window, result.title) = (frame ?? .zero, about.string(kAXTitleAttribute)) }
            let hasSize = frame.map { $0.width > 1 && $0.height > 1 } ?? false
            let layer = ElementContext.layer(role: role, subrole: subrole)
            // What opens on top may reach past the window it belongs to.
            if layer != nil || role == "AXWindow" { visit.clip = frame ?? visit.clip }
            if hasSize, let frame, !frame.intersects(visit.clip) {
                result.hasHidden = true
                continue
            }
            if visit.isInPage, let frame, !hasSize {
                // One point each way is a text for screen readers only.
                if listed.contains(role), max(frame.width, frame.height) > 1 { result.hasHidden = true }
                if !visit.isPutOff {
                    visit.isPutOff = true
                    putOff.append(visit)
                    continue
                }
            } else {
                // What is out of view does not count, or the start of a long page would use up the limit.
                seen += 1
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
                note(more.error)
                let value = String(more.string(kAXValueAttribute).prefix(longest))
                let isUnnamed = [title, label, placeholder, help].allSatisfy(\.isEmpty)
                // An empty field without a name is still one to type into.
                if !isUnnamed || !id.isEmpty || !value.isEmpty || AXNode.textRoles.contains(role)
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
            let (children, isPart, error) = inView(node, role: role)
            note(error)
            if isPart { result.hasHidden = true }
            if role == "AXWebArea" {
                visit.isInPage = true
                if !children.isEmpty { result.hasPage = true }
            }
            stack += children.reversed().map {
                Visit(node: $0, clip: visit.clip, ancestor: visit.ancestor, dialog: visit.dialog, layer: visit.layer, around: visit.around, isInPage: visit.isInPage)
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
    private static func inView(_ node: AXNode, role: String) -> (nodes: [AXNode], isPart: Bool, error: AXError) {
        var children: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(node.element, kAXChildrenAttribute as CFString, &children)
        let all = (children as? [AXUIElement] ?? []).map(AXNode.init)
        guard all.count > 50 else { return (all, false, error) }
        for name in [kAXVisibleRowsAttribute, kAXVisibleChildrenAttribute] {
            guard let some = node.attr(name) as? [AXUIElement], !some.isEmpty, some.count < all.count else { continue }
            var nodes = some.map(AXNode.init)
            if let header = node.attr(kAXHeaderAttribute), CFGetTypeID(header) == AXUIElementGetTypeID() {
                nodes.insert(AXNode(header as! AXUIElement), at: 0)
            }
            return (nodes, true, error)
        }
        return (all, false, error)
    }

    /// The window that has the keyboard, or would have it if the app were in front. An app lists its windows from the front.
    private static func front(_ root: AXNode) -> AXNode? {
        for name in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let window = root.attr(name), CFGetTypeID(window) == AXUIElementGetTypeID() { return AXNode(window as! AXUIElement) }
        }
        return root.windows.first
    }

    /// Open menus, popovers, sheets and dialogs, found without a walk. Once time is up the walk does not begin, and says that it is late.
    private static func onTop(_ root: AXNode, _ windows: [AXNode], inFront: Bool, until end: ContinuousClock.Instant) -> [(node: AXNode, layer: String)] {
        var found: [(node: AXNode, layer: String)] = []
        func add(_ node: AXNode) {
            guard ContinuousClock.now < end, let layer = ElementContext.layer(role: node.role, subrole: ScreenReader.subrole(of: node)), let frame = node.frame, frame.width > 1, frame.height > 1,
                !found.contains(where: { CFEqual($0.node.element, node.element) })
            else { return }
            found.append((node, layer))
        }
        // A dialog window of its own may be behind the one in front.
        root.children.filter { !inFront || $0.role != "AXWindow" }.forEach(add)
        for window in windows {
            add(window)
            window.children.forEach(add)
        }
        if let bar = root.attr(kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() {
            for item in AXNode(bar as! AXUIElement).children where (item.attr(kAXSelectedAttribute) as? Bool) == true { item.children.forEach(add) }
        }
        var next = root.focused
        for _ in 0..<16 {
            guard ContinuousClock.now < end, let node = next, !["AXApplication", "AXWindow"].contains(node.role) else { break }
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
    /// Why nothing, or not all, was read.
    private(set) var error = AXError.success

    init(_ node: AXNode, _ names: [String]) {
        var array: CFArray?
        error = AXUIElementCopyMultipleAttributeValues(node.element, names as CFArray, [], &array)
        guard error == .success, let found = array as? [CFTypeRef], found.count == names.count else { return }
        for (name, value) in zip(names, found) {
            // One that is missing comes back as an error value.
            guard CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError else {
                values[name] = value
                continue
            }
            var why = AXError.success
            AXValueGetValue(value as! AXValue, .axError, &why)
            if [.cannotComplete, .invalidUIElement].contains(why) { error = why }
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
