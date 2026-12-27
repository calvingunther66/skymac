import CoreGraphics
import Testing

@testable import SkymacApp
@testable import SkymacControl

/// How act is asked to work out of sight.
@MainActor
@Suite struct HiddenStepTests {
    private func step(_ item: [String: Any]) -> Step? { try? MacTools.step(item, picture: nil).get() }

    @Test func openTakesHidden() {
        #expect(step(["open": "Calculator", "hidden": true]) == .openHidden("Calculator"))
        #expect(step(["open": "Calculator", "hidden": true, "show": true]) == .openHidden("Calculator"))
        #expect(step(["open": "Calculator", "hidden": false]) == .open("Calculator", show: true))
        // Anything unclear opens nothing, in sight or not.
        #expect(step(["open": "Calculator", "hidden": "yes"]) == nil)
    }
}
