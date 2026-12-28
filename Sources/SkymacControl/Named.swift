import AppKit
import FreefallClient
import FreefallCore
import SkymacCore

/// What a rule needs to find a control that the person named. It only reads.
extension Hands {
    /// Whether there is anything to work in.
    public func hasWindow(_ app: NSRunningApplication) async -> Bool {
        let pid = app.processIdentifier
        return await away { !AXNode.application(pid: pid).windows.isEmpty }
    }

    /// The one enabled control in view with exactly this name, in the window in front. Nil if there is none, if there are two, or if
    /// there could be another one that was not read.
    public func control(named name: String, _ kind: QuickRequest.Kind?, in app: NSRunningApplication, for request: String?) async throws(HandsError) -> String? {
        try await find(named: name, kind, in: app, for: request).id
    }

    /// The same, with what was read to find it.
    public func find(named name: String, _ kind: QuickRequest.Kind?, in app: NSRunningApplication, for request: String?) async throws(HandsError) -> (id: String?, reading: Reading) {
        let reading = try await read(app, limit: 1300, for: request, quickly: true)
        try check(request)
        return (Self.only(name, kind, in: reading), reading)
    }

    /// Whether any control has exactly this name, whatever it is and whether or not it can be pressed.
    public static func isName(_ name: String, in reading: Reading) -> Bool {
        reading.controls.contains { $0.names.contains { flat($0) == flat(name) } }
    }

    /// Whether that control is still as it was: the same role and names, moved by a point at most.
    static func isSame(_ seen: Reading.Control, in now: Reading) -> Bool {
        guard let control = now.controls.first(where: { $0.id == seen.id }) else { return false }
        let moved = [control.frame.minX - seen.frame.minX, control.frame.minY - seen.frame.minY, control.frame.width - seen.frame.width, control.frame.height - seen.frame.height]
        return control.role == seen.role && control.names == seen.names && control.isEnabled && moved.allSatisfy { abs($0) <= 1 }
    }

    /// The item in the app's menus with this key and Command alone. A web page can take the keys for itself, but not the menu.
    /// Nil if there is none, or if it is switched off.
    public func menuItem(for key: String, in app: NSRunningApplication, for request: String?) async throws(HandsError) -> String? {
        guard AXPermission.trusted else { throw .needsAccessibility }
        if let why = offLimits(app, for: request) { throw .offLimits(why) }
        let pid = app.processIdentifier
        let found = await away { () -> (AXNode, ElementSnapshot)? in
            guard let bar = AXNode.application(pid: pid).attr(kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
            let end = ContinuousClock.now + .seconds(Self.quickly)
            for menu in AXNode(bar as! AXUIElement).children.flatMap(\.children) {
                for item in menu.children {
                    guard ContinuousClock.now < end else { return nil }
                    // 0 is Command alone.
                    guard item.string(kAXMenuItemCmdCharAttribute) == key, item.attr(kAXMenuItemCmdModifiersAttribute) as? Int == 0 else { continue }
                    return ElementReader.snapshot(item).flatMap { $0.enabled ? (item, $0) : nil }
                }
            }
            return nil
        }
        try check(request)
        return found.map { reader(for: request).know($0, $1) }
    }

    static func only(_ name: String, _ kind: QuickRequest.Kind?, in reading: Reading) -> String? {
        guard reading.isWhole else { return nil }
        return only(name, kind, among: reading.controls)
    }

    static func only(_ name: String, _ kind: QuickRequest.Kind?, among controls: [Reading.Control]) -> String? {
        let roles: Set =
            switch kind {
            case .button: ["AXButton", "AXMenuButton", "AXPopUpButton"]
            case .link: ["AXLink"]
            case nil: AXNode.pressRoles
            }
        // A row or a field with that name could be meant too, unless they said what it is.
        let found = controls.filter { control in
            control.isActionable && control.isEnabled && (kind == nil || roles.contains(control.role)) && control.names.contains { flat($0) == flat(name) }
        }
        guard Set(found.map(\.id)).count == 1, let one = found.first, roles.contains(one.role) else { return nil }
        return one.id
    }

    /// Upper and lower case, spaces and the dots of "Save As…" make no difference.
    private static func flat(_ name: String) -> String {
        let name = name.lowercased().replacing("\u{2019}", with: "'").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return name.trimmingCharacters(in: CharacterSet(charactersIn: ".… "))
    }
}

extension StepResult {
    /// Why it did not work: the first sentence, without the advice for a brain. Nil if it worked.
    public var why: String? {
        guard case .failed(let why) = self else { return nil }
        let text = why.replacing(/\ \([^)]*\)/, with: "")
        let first = text.range(of: ". ").map { String(text[..<$0.lowerBound]) } ?? text
        return first.hasSuffix(".") ? first : first + "."
    }

    /// The same, as the person is told.
    public var forPerson: String? {
        guard let text = why?.replacing(/^the person did not/, with: "you did not").replacing(/^the person is/, with: "you are") else { return nil }
        // skymac is always lower case.
        return text.hasPrefix("skymac") ? text : text.prefix(1).uppercased() + text.dropFirst()
    }
}
