import SkymacCore
import Testing

@testable import SkymacControl

/// Which request may go on. Nothing here acts: the only step is to wait. One at a time: the look through the installed
/// apps below holds the main actor for about a second, and a step's end is timed here.
@MainActor
@Suite(.serialized) struct RequestTests {
    private let hands = Hands(log: ActionLog(nil)) { _ in true }
    private let over = StepResult.failed(HandsError.over.localizedDescription)
    private let stopped = StepResult.failed(HandsError.stopped.localizedDescription)

    /// No test listens to real keys.
    init() { hands.startTap = { true } }

    private func wait(_ seconds: Double = 0, for request: String?) async -> StepResult { await hands.run(.wait(seconds: seconds), in: nil, for: request) }

    /// The words of a search are often in the address.
    @Test func onlyTheSiteOfAnAddressIsNamed() {
        #expect(hands.place("notes") == "Notes" && hands.place("/Applications/") == "Applications")
        #expect(hands.place(" https://ana:pw@example.com/find?q=secret#secret") == "example.com")
        #expect(hands.place("mailto:ana@example.com?body=secret") == "a link")
        // What is not there cannot be opened, so nothing says that these are names.
        for text in ["example.com?q=secret", "example.com/find?q=secret", "example.com/secret", "//secret/x", "/find?q=secret", "~/secret.pdf", "secret"] {
            #expect(hands.place(text) == "something", "\(text)")
        }
    }

    /// The words of a row, a link or a suggestion can be a message, or what was just typed.
    @Test func onlyAControlsOwnLabelIsNamed() {
        func label(_ role: String, _ name: String, title: String = "", label: String = "") -> String? {
            Hands.label(ActionTarget(role: role, names: [name]), [title, label, "", "id"].joined(separator: "\u{1F}"))
        }
        #expect(label("AXButton", "Send", title: "Send") == "Send" && label("AXMenuItem", "Copy", label: "Copy") == "Copy")
        #expect(label("AXSearchField", "Search") == "Search")
        #expect(label("AXButton", "secret") == nil)
        for role in ["AXRow", "AXCell", "AXStaticText", "AXLink", "AXGroup"] { #expect(label(role, "secret", title: "secret") == nil, "\(role)") }
    }

    @Test func onlyTheRunningRequestGetsAnythingDone() async {
        #expect(await wait(for: nil) == over)
        let first = hands.begin()
        #expect(await wait(for: first) == .done("waited"))
        #expect(await wait(for: nil) == over)
        let second = hands.begin()
        #expect(await wait(for: first) == over)
        #expect(await wait(for: second) == .done("waited"))
        hands.end()
        #expect(await wait(for: second) == over)
    }

    @Test func aStepUnderWayEndsWithItsRequest() async throws {
        let first = hands.begin()
        async let result = wait(8, for: first)
        try await Task.sleep(for: .milliseconds(100))
        let start = ContinuousClock.now
        _ = hands.begin()
        #expect(await result == over)
        #expect(start.duration(to: .now) < .seconds(2))
    }

    @Test func aStopLastsUntilTheNextRequest() async {
        let first = hands.begin()
        hands.stop()
        #expect(await wait(for: first) == stopped)
        hands.end()
        #expect(await wait(for: first) == stopped)
        let second = hands.begin()
        #expect(await wait(for: first) == over)
        #expect(await wait(for: second) == .done("waited"))
    }

    @Test func listensForEscapeFromTheStartOfARequest() {
        var (starts, works) = (0, false)
        hands.startTap = {
            starts += 1
            return works
        }
        #expect(starts == 0)
        _ = hands.begin()
        #expect(starts == 1)
        // It did not start, so the next request tries again. Once is enough.
        works = true
        _ = hands.begin()
        _ = hands.begin()
        #expect(starts == 2)
    }

    @Test func escapeTwiceStopsOnlyDuringARequest() {
        var stops = 0
        hands.onStop = { stops += 1 }
        hands.hearEscape(at: 1)
        hands.hearEscape(at: 1.3)
        #expect(stops == 0 && !hands.isStopped)
        // One from just before the request is not the first of two.
        hands.hearEscape(at: 2)
        _ = hands.begin()
        hands.hearEscape(at: 2.3)
        #expect(!hands.isStopped)
        hands.hearEscape(at: 2.6)
        #expect(stops == 1 && hands.isStopped)
        _ = hands.begin()
        hands.end()
        hands.hearEscape(at: 60)
        hands.hearEscape(at: 60.3)
        #expect(stops == 1 && !hands.isStopped)
    }
}
