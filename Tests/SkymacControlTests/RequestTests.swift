import Testing

@testable import SkymacControl

/// Which request may go on. Nothing here acts: the only step is to wait.
@MainActor
@Suite struct RequestTests {
    private let hands = Hands(log: ActionLog(nil)) { _ in true }
    private let over = StepResult.failed(HandsError.over.localizedDescription)
    private let stopped = StepResult.failed(HandsError.stopped.localizedDescription)

    /// No test listens to real keys.
    init() { hands.startTap = { true } }

    private func wait(_ seconds: Double = 0, for request: String?) async -> StepResult { await hands.run(.wait(seconds: seconds), in: nil, for: request) }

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
