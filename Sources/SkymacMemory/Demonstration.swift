import Foundation

/// One click, scroll, shortcut or run of typing, as it was recorded.
public struct RecordedAction: Equatable, Sendable {
    public enum Kind: String, Sendable { case click, scroll, shortcut, typing }

    public var time: Date
    public var kind: Kind
    public var app: String
    public var bundleID: String?
    public var window: String?
    public var address: String?
    /// The control it landed on: its accessibility role, name and developer's name.
    public var role: String?
    public var name: String?
    public var identifier: String?
    public var button: String?
    public var count = 1
    public var keys: String?
    /// How many characters. Which ones is never recorded.
    public var typed = 0
    public var right = 0.0
    public var down = 0.0
    /// The picture just after it, or the one before.
    public var moment: Int64?
}

/// What the person showed, put into words that a brain can follow with look and act.
public struct Demonstration: Equatable, Sendable {
    public struct Step: Equatable, Sendable {
        public let time: Date
        /// Set when the app or window is not the one of the step before.
        public let place: String?
        public let what: String
        public let moment: Int64?
    }

    public let steps: [Step]
    /// Steps that were kept back for privacy.
    public let hidden: Int

    /// `own`: skymac's bundle id. Talking to skymac is not part of the task.
    public init(_ actions: [RecordedAction], hidden: Int = 0, own: String = "io.github.calvingunther66.skymac") {
        var merged: [RecordedAction] = []
        for action in actions where action.bundleID?.hasPrefix(own) != true {
            if let last = merged.last, last.kind == action.kind, last.bundleID == action.bundleID, last.window == action.window {
                if action.kind == .scroll, action.time.timeIntervalSince(last.time) < 20 {
                    merged[merged.count - 1].down += action.down
                    merged[merged.count - 1].right += action.right
                    merged[merged.count - 1].moment = action.moment ?? last.moment
                    continue
                }
                if action.kind == .typing, last.role == action.role, last.name == action.name, last.identifier == action.identifier {
                    merged[merged.count - 1].typed += action.typed
                    merged[merged.count - 1].moment = action.moment ?? last.moment
                    continue
                }
                // The recorder keeps the first and the second press of a double click.
                if action.kind == .click, action.count > last.count, action.name == last.name, action.time.timeIntervalSince(last.time) < 1 {
                    merged[merged.count - 1].count = action.count
                    merged[merged.count - 1].moment = action.moment ?? last.moment
                    continue
                }
            }
            merged.append(action)
        }
        var place: String?
        steps = merged.map { action in
            var here = "In \(action.app)"
            if let window = action.window, !window.isEmpty { here += ", window “\(Self.line(window))”" }
            if let address = action.address { here += ", at \(address)" }
            defer { place = here }
            return Step(time: action.time, place: here == place ? nil : here, what: Self.says(action), moment: action.moment)
        }
        self.hidden = hidden
    }

    /// Two steps for one press, one for the window and one for the words, read badly. One line each.
    public var lines: [String] {
        steps.enumerated().map { index, step in
            (step.place.map { "\($0):\n" } ?? "") + "\(index + 1). \(step.what)" + (step.moment.map { " [moment \($0)]" } ?? "")
        }
    }

    private static func says(_ action: RecordedAction) -> String {
        let role = (action.role ?? "").replacing("AX", with: "").lowercased()
        var target: String?
        if let name = action.name, !name.isEmpty { target = "\(role.isEmpty ? "control" : role) “\(line(name))”" }
        // A name such as _NS:32 changes with every build of the app.
        else if let id = action.identifier, !id.isEmpty, !id.hasPrefix("_NS:") { target = "\(role.isEmpty ? "control" : role) with the identifier \(line(id))" }
        else if !role.isEmpty, role != "unknown" { target = "a \(role) without a name" }
        switch action.kind {
        case .click:
            let verb = action.button == "right" ? "right-click" : action.count >= 3 ? "triple-click" : action.count == 2 ? "double-click" : "click"
            return "\(verb) \(target ?? "something skymac could not name")"
        case .typing: return "type \(action.typed) characters\(target.map { " into \($0)" } ?? "") (what was typed is not recorded)"
        case .shortcut: return "press \(action.keys ?? "a shortcut")"
        case .scroll:
            // The recorder stores the wheel's direction: negative moves down the page.
            let isSideways = abs(action.right) > abs(action.down)
            return "scroll \(isSideways ? (action.right < 0 ? "right" : "left") : (action.down < 0 ? "down" : "up"))"
        }
    }

    private static func line(_ text: String) -> String {
        let flat = text.replacing(/\s+/, with: " ")
        return flat.count > 90 ? flat.prefix(90) + "…" : flat
    }
}
