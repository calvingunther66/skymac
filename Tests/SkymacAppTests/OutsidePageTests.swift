import AppKit
import SkymacControl
import SwiftUI
import Testing

@testable import SkymacApp

/// The switch for programs outside skymac, on the page. No window is shown.
@MainActor
@Suite(.serialized) struct OutsidePageTests {
    @Test func turningItOnNeedsARealClick() throws {
        let suite = "skymac.tests.outside-page"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        var turned: [Bool] = []
        let page = ClaudePage(program: nil, setOutside: { turned.append($0); return true }, command: "/a/skymac-cli").defaultAppStorage(defaults)
        let host = NSHostingView(rootView: page.frame(width: 700, height: 900))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: .now + 0.3)
        func find(_ view: NSView) -> RealButtonView? { view as? RealButtonView ?? view.subviews.lazy.compactMap(find).first }
        let button = try #require(find(host))
        #expect(button.accessibilityLabel() == "Turn on: " + ClaudePage.outsideLabel)
        #expect(!button.accessibilityPerformPress())
        // A click that a program made.
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        for (type, act) in [(NSEvent.EventType.leftMouseDown, button.mouseDown(with:)), (.leftMouseUp, button.mouseUp(with:))] {
            act(
                try #require(
                    NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                        eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        #expect(turned.isEmpty)
    }

    @Test func theLineToCopyIsSafeToPaste() {
        #expect(ClaudePage.addLine("/Applications/Skymac.app/Contents/MacOS/skymac-cli") == "claude mcp add skymac -- /Applications/Skymac.app/Contents/MacOS/skymac-cli mcp")
        #expect(ClaudePage.addLine("/My Apps/Ana's/skymac-cli") == #"claude mcp add skymac -- '/My Apps/Ana'\''s/skymac-cli' mcp"#)
    }

    @Test func theSwitchIsFoundBySearch() {
        #expect(WindowPage.settings(matching: "mcp") == [.claude])
        #expect(SettingsSearch.hits(matching: "command line").map(\.id).contains("claude.outside"))
    }

    @Test func anOutsideStopIsNotPutOnThePerson() {
        var island = Island()
        _ = island.take(.began(id: "one", text: "words", place: Agent.outsidePlace), at: .now)
        _ = island.take(.ended(id: "one", .stopped, speech: nil), at: .now)
        #expect(island.line == "It was stopped." && island.place == Agent.outsidePlace)
    }
}
