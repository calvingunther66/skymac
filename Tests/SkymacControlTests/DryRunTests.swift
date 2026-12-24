import CoreGraphics
import FreefallClient
import SkymacCore
import Testing

@testable import SkymacControl

@MainActor
@Suite struct DryRunTests {
    private func button(at frame: CGRect) -> ScreenElement {
        ScreenElement(
            id: 1, role: "AXButton", name: "Search", identifier: "search-button", frame: frame,
            isEnabled: true)
    }

    @Test func plansAClickInTheMiddleAndSendsNothing() throws {
        let display = Displays.main
        let frame = CGRect(x: display.x + 101, y: display.y + 203, width: 60, height: 24)
        let dryRun = DryRun()
        let click = try dryRun.plan(button(at: frame), in: "FixtureApp")
        #expect(abs(click.point.x - frame.midX) <= 1)
        #expect(abs(click.point.y - frame.midY) <= 1)
        #expect(click.events.count == 3)
        #expect(click.events.map { $0.prefix { $0 != "(" } } == ["mouse_move", "mouse_down", "mouse_up"])
        #expect(dryRun.sentEvents == 0)
    }

    @Test func refusesAControlThatIsOnNoDisplay() {
        #expect(throws: DryRunError.offScreen) {
            try DryRun().plan(
                button(at: CGRect(x: -90_000, y: 0, width: 10, height: 10)), in: "FixtureApp")
        }
    }

    @Test func refusesAControlThatWasNotListed() {
        #expect(throws: DryRunError.changed("not in the latest list")) {
            try DryRun().plan(button(at: CGRect(x: 100, y: 100, width: 10, height: 10)))
        }
    }
}
