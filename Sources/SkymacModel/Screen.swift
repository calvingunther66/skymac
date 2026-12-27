import CoreGraphics
import Foundation

/// A control as a model is shown it.
public struct ModelElement: Equatable, Sendable {
    public var id: String
    public var role: String
    public var name: String
    /// Never sent for a password field.
    public var value: String?
    /// From 0 to 1 of the view, from the top left. What sticks out is cut off.
    public var frame: CGRect
    public var isEnabled: Bool
    /// "sheet", "menu" and so on, if it lies on top.
    public var layer: String?

    public init(id: String, role: String, name: String, value: String? = nil, frame: CGRect, isEnabled: Bool = true, layer: String? = nil) {
        (self.id, self.role, self.name, self.value, self.frame, self.isEnabled, self.layer) = (id, role, name, value, frame, isEnabled, layer)
    }
}

/// One whole screen. Nothing else of the Mac goes to a model.
public struct ModelScreen: Equatable, Sendable {
    public var app: String
    public var window: String
    /// The size of the window in points.
    public var view: CGSize
    public var elements: [ModelElement]
    /// The ids that may be meant. "none" is added.
    public var options: [String]?

    public init(app: String, window: String, view: CGSize, elements: [ModelElement], options: [String]? = nil) {
        (self.app, self.window, self.view, self.elements, self.options) = (app, window, view, elements, options)
    }

    func message(session: String, n: Int, at: Double, results: [JSON]) -> JSON {
        var fields: [String: JSON] = [
            "type": "observe", "session": .string(session), "n": .int(n), "at": .double(at), "app": .string(app), "window": .string(window),
            "elements": .array(elements.map(Self.json)),
        ]
        if view.width > 0, view.height > 0 { fields["view"] = ["width": .double(view.width), "height": .double(view.height)] }
        if let options { fields["options"] = .array((options.filter { $0 != Messages.none } + [Messages.none]).map(JSON.string)) }
        if !results.isEmpty { fields["results"] = .array(results) }
        return .object(fields)
    }

    private static func json(_ element: ModelElement) -> JSON {
        let shown = element.frame.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        let frame = shown.isNull ? [0, 0, 0, 0] : [shown.minX, shown.minY, shown.width, shown.height]
        var fields: [String: JSON] = [
            "id": .string(element.id), "role": .string(element.role), "name": .string(element.name),
            "frame": .array(frame.map { .double($0.isFinite ? min(max($0, 0), 1) : 0) }),
        ]
        if let value = element.value, !Messages.isPassword(element.role) { fields["value"] = .string(value) }
        if !element.isEnabled { fields["enabled"] = .bool(false) }
        if let layer = element.layer { fields["layer"] = .string(layer) }
        return .object(fields)
    }
}

/// What a model said when it was asked which control is meant.
public enum ModelAnswer: Equatable, Sendable {
    case pick(String)
    /// None of them.
    case none
    /// Not connected, not this job, out of time, cancelled, gave up, or output that breaks a rule.
    case noAnswer
}

/// One step that a model would take. In this version nothing carries it out.
public enum ModelStep: Equatable, Sendable {
    case press(String)
    case click(x: Double, y: Double)
    case type(String, into: String?, replace: Bool)
    case keys([String])
    case scroll(down: Int, right: Int, over: String?)
    case wait(Double)
    case open(String, show: Bool)
    case path
    case done(String)

    /// The name of its kind, as on the wire.
    public var kind: String {
        switch self {
        case .press: "press"
        case .click: "click"
        case .type: "type"
        case .keys: "keys"
        case .scroll: "scroll"
        case .wait: "wait"
        case .open: "open"
        case .path: "path"
        case .done: "done"
        }
    }

    /// From an output that was checked.
    init?(_ output: JSON) {
        if let line = output["done"]?.string {
            self = .done(line)
            return
        }
        guard let step = output["propose"] else { return nil }
        if let id = step["press"]?.string {
            self = .press(id)
        } else if let point = step["click"], let x = point["x"]?.number, let y = point["y"]?.number {
            self = .click(x: x, y: y)
        } else if let text = step["type"]?.string {
            self = .type(text, into: step["into"]?.string, replace: step["replace"]?.bool ?? false)
        } else if let keys = step["keys"]?.array {
            self = .keys(keys.compactMap(\.string))
        } else if let scroll = step["scroll"] {
            self = .scroll(down: scroll["down"]?.int ?? 0, right: scroll["right"]?.int ?? 0, over: scroll["over"]?.string)
        } else if let seconds = step["wait"]?.number {
            self = .wait(seconds)
        } else if let what = step["open"]?.string {
            self = .open(what, show: step["show"]?.bool ?? false)
        } else if step["path"] != nil {
            self = .path
        } else {
            return nil
        }
    }
}

public struct ModelProposal: Equatable, Sendable {
    public let step: ModelStep
    /// From sending the screen that it saw.
    public let seconds: Double
}
