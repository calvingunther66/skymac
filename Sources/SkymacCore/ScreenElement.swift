import CoreGraphics

/// A named control on the screen, as a brain or a person can refer to it.
public struct ScreenElement: Identifiable, Equatable, Sendable {
    /// Its number in the list it came from.
    public let id: Int
    /// The accessibility role, such as AXButton.
    public let role: String
    public let name: String
    /// What the app's developer calls it, if anything.
    public let identifier: String?
    /// Global points, with the origin at the top left of the main display.
    public let frame: CGRect
    public let isEnabled: Bool

    public init(
        id: Int, role: String, name: String, identifier: String?, frame: CGRect, isEnabled: Bool
    ) {
        self.id = id
        self.role = role
        self.name = name
        self.identifier = identifier
        self.frame = frame
        self.isEnabled = isEnabled
    }
}

/// A click that was worked out and not made.
public struct PlannedClick: Equatable, Sendable {
    public let app: String
    public let element: ScreenElement
    /// Global points, like `ScreenElement.frame`.
    public let point: CGPoint
    /// The input events it would take, in order, for a person to read.
    public let events: [String]

    public init(app: String, element: ScreenElement, point: CGPoint, events: [String]) {
        self.app = app
        self.element = element
        self.point = point
        self.events = events
    }
}
