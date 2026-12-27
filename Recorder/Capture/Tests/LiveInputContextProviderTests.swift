import XCTest
import CoreGraphics
import RecorderShared
@testable import RecorderCapture

/// Exercises the real CoreGraphics display/window APIs. Accessibility is not assumed to be granted
/// to the test runner, so these assert only what must hold either way.
final class LiveInputContextProviderTests: XCTestCase {

    func testDisplayLayoutDescribesRealDisplaysInPointsAndPixels() throws {
        let layout = LiveInputContextProvider.displayLayout()
        try XCTSkipIf(layout.isEmpty, "no active display (headless environment)")

        for display in layout {
            XCTAssertGreaterThan(display.width, 0)
            XCTAssertGreaterThan(display.height, 0)
            XCTAssertGreaterThanOrEqual(display.scale, 1, "pixels per point is at least 1")
            XCTAssertGreaterThanOrEqual(display.pixelWidth, Int(display.width))
            XCTAssertEqual(display.scale, Double(display.pixelWidth) / display.width, accuracy: 0.001)
        }
        let main = CGMainDisplayID()
        XCTAssertTrue(layout.contains { $0.id == main })
    }

    /// skymac's hidden display is left out. Here the test says that each one is it.
    func testDisplayLayoutLeavesOutTheHiddenDisplay() {
        XCTAssertTrue(LiveInputContextProvider.displayLayout(isHidden: { _ in true }).isEmpty)
        XCTAssertEqual(LiveInputContextProvider.displayLayout(isHidden: { _ in false }).count, LiveInputContextProvider.displayLayout().count)
    }

    func testContextAtAPointOnTheMainDisplayFillsGeometry() async throws {
        let layout = LiveInputContextProvider.displayLayout()
        let main = try XCTUnwrap(layout.first { $0.id == CGMainDisplayID() }, "main display missing from layout")
        let center = CGPoint(x: main.x + main.width / 2, y: main.y + main.height / 2)

        let context = await LiveInputContextProvider().context(at: center, wantsElements: false)

        XCTAssertEqual(context.displayID, main.id)
        XCTAssertEqual(context.displayPixelWidth, main.pixelWidth)
        XCTAssertEqual(context.displayScale, main.scale)
        XCTAssertEqual(context.displays.map(\.id), layout.map(\.id))
        XCTAssertTrue(context.axElements.isEmpty, "elements are only gathered on request")
    }

    func testOwnProcessIsRecognisedSoItIsNeverInspectedWithAccessibility() {
        XCTAssertTrue(LiveInputContextProvider.isOwnProcess(ProcessInfo.processInfo.processIdentifier))
        XCTAssertFalse(LiveInputContextProvider.isOwnProcess(1), "launchd is not us")
    }

    func testAClickOnOneOfOurFloatingWindowsIsOurs() {
        let me = ProcessInfo.processInfo.processIdentifier
        func window(_ pid: pid_t, _ layer: Int, owner: String = "App") -> LiveInputContextProvider.WindowHit {
            .init(pid: pid, bundleID: nil, ownerName: owner, title: nil, frame: CGRect(x: 0, y: 0, width: 100, height: 100), layer: layer)
        }
        func target(_ windows: [LiveInputContextProvider.WindowHit], takesClick: Bool = true) -> String {
            switch LiveInputContextProvider.clickTarget(at: CGPoint(x: 50, y: 50), in: windows, ownWindowTakesClick: { _ in takesClick }) {
            case .ownApp: "ours"
            case .window(let hit): "window \(hit.pid)"
            case .chrome(let pid): "chrome \(pid.map(String.init) ?? "frontmost")"
            }
        }
        XCTAssertEqual(target([window(me, 101), window(7, 0)]), "ours", "the timeline over another app")
        XCTAssertEqual(target([window(me, 25), window(3, 24, owner: "Window Server")]), "ours", "our item in the menu bar")
        XCTAssertEqual(target([window(me, 101), window(7, 0)], takesClick: false), "window 7", "Claude's pointer lets clicks through")
        XCTAssertEqual(target([window(7, 0), window(me, 0)]), "window 7", "ours is behind")
        XCTAssertEqual(target([window(me, 0)]), "ours")
        XCTAssertEqual(target([window(9, 101)]), "chrome 9", "another app's menu")
        XCTAssertEqual(target([window(3, 24, owner: "Window Server")]), "chrome frontmost", "the menu bar")
        XCTAssertEqual(target([]), "chrome frontmost")
    }

    func testDisplayContainsUsesGlobalTopLeftPoints() {
        let secondary = InputDisplayGeometry(
            id: 2, x: 1512, y: -200, width: 1920, height: 1080, pixelWidth: 1920, pixelHeight: 1080, scale: 1
        )
        XCTAssertTrue(secondary.contains(CGPoint(x: 1600, y: -100)))
        XCTAssertFalse(secondary.contains(CGPoint(x: 1000, y: 100)))
        XCTAssertFalse(secondary.contains(CGPoint(x: 1512 + 1920, y: 0)), "right edge is exclusive")
    }

    func testConcurrentRequestsDegradeInsteadOfQueueingSnapshots() async {
        let provider = LiveInputContextProvider()
        let point = CGPoint(x: 100, y: 100)
        async let first = provider.context(at: point, wantsElements: true)
        async let second = provider.context(at: point, wantsElements: true)
        async let third = provider.context(at: point, wantsElements: true)
        let results = await [first, second, third]
        // Whatever order they ran in, requests that arrived while another was in flight must not
        // all pay for a snapshot.
        XCTAssertEqual(results.count, 3)
        XCTAssertTrue(results.contains { $0.axSnapshotTruncated } || results.allSatisfy { $0.axElements.isEmpty })
    }
}
