import AppKit
import SkymacControl
import Testing

@testable import SkymacApp

@MainActor
@Suite struct ApprovalCardTests {
    private func click(_ type: CGEventType, source: CGEventSource?) -> NSEvent? {
        CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: .zero, mouseButton: .left).flatMap(NSEvent.init)
    }

    @Test func aProgramCannotSayYes() throws {
        var answers = 0
        let button = RealButtonView("Allow", true) { answers += 1 }
        button.frame = NSRect(x: 0, y: 0, width: 100, height: 34)
        #expect(button.accessibilityPerformPress() == false)
        for source in [nil, CGEventSource(stateID: .hidSystemState), CGEventSource(stateID: .combinedSessionState), CGEventSource(stateID: .privateState)] {
            let (down, up) = (try #require(click(.leftMouseDown, source: source)), try #require(click(.leftMouseUp, source: source)))
            #expect(!RealClick.made(down))
            button.mouseDown(with: down)
            button.mouseUp(with: up)
        }
        #expect(answers == 0)
    }

    @Test func aKeyIsNotAClick() { #expect(!RealClick.made(nil)) }
}
