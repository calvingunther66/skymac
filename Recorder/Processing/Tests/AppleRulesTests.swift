import XCTest
@testable import RecorderShared
@testable import RecorderDatabase
@testable import RecorderProcessing

/// The pure rules of when Apple is asked and for which screens first.
final class AppleRulesTests: XCTestCase {
    func testWhoIsThere() {
        let cases: [(Presence, Bool)] = [
            (Presence(idleSeconds: 299), false),
            (Presence(idleSeconds: 300), true),
            (Presence(idleSeconds: 3_000, keptAwake: true), false),
            (Presence(idleSeconds: 0, locked: true), true),
            (Presence(idleSeconds: 0, locked: true, keptAwake: true), true),
        ]
        for (presence, away) in cases { XCTAssertEqual(presence.isAway, away, "\(presence)") }
    }

    func testOnlyAnotherAppsDisplayAssertionCounts() {
        func held(_ type: String, level: Int = 255, by process: Int = 7) -> Bool {
            Presence.keepsDisplayAwake([process: [["AssertType": type, "AssertLevel": level]]], besides: 1)
        }
        XCTAssertTrue(held("PreventUserIdleDisplaySleep"))
        XCTAssertTrue(held("NoDisplaySleepAssertion"))
        XCTAssertFalse(held("PreventUserIdleSystemSleep"))
        XCTAssertFalse(held("PreventUserIdleDisplaySleep", level: 0))
        XCTAssertFalse(held("PreventUserIdleDisplaySleep", by: 1), "skymac's own")
    }

    func testWhyARequestWaits() {
        let idle = Presence(idleSeconds: 600), there = Presence(idleSeconds: 1)
        let onPower = WorkConditions(onPower: true, idleSeconds: 1)
        XCTAssertNil(AppleWait.reason(onPower, idle, onlyWhileAway: true))
        XCTAssertEqual(AppleWait.reason(onPower, there, onlyWhileAway: true), .present, "power is not away")
        XCTAssertNil(AppleWait.reason(onPower, there, onlyWhileAway: false))
        var work = onPower
        work.hot = true
        XCTAssertEqual(AppleWait.reason(work, idle, onlyWhileAway: true), .mac(.hot))
        XCTAssertEqual(
            AppleWait.reason(WorkConditions(onPower: false, idleSeconds: 600, battery: 0.1), idle, onlyWhileAway: false), .mac(.lowBattery))
    }

    func testTheWaitAfterApplesLimit() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        func ms(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Int64 {
            let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
            return Int64(date.timeIntervalSince1970 * 1000)
        }
        let first = AppleDailyLimit.met(after: nil, nowMs: ms(30, 12), calendar: calendar)
        XCTAssertEqual(first, AppleDailyLimit(untilMs: ms(31, 0, 15), retries: 0))
        XCTAssertEqual(AppleDailyLimit.met(after: first, nowMs: ms(30, 13), calendar: calendar), first, "a Test meanwhile")
        let second = AppleDailyLimit.met(after: first, nowMs: ms(31, 1), calendar: calendar)
        XCTAssertEqual(second, AppleDailyLimit(untilMs: ms(31, 4), retries: 1))
        let third = AppleDailyLimit.met(after: second, nowMs: ms(31, 5), calendar: calendar)
        XCTAssertEqual(third, AppleDailyLimit(untilMs: ms(31, 8), retries: 2))
        XCTAssertEqual(
            AppleDailyLimit.met(after: third, nowMs: ms(31, 9), calendar: calendar).untilMs,
            Int64(calendar.date(from: DateComponents(year: 2027, month: 1, day: 1, minute: 15))!.timeIntervalSince1970 * 1000))
        // A week later the old record says nothing: midnight again, not three hours.
        XCTAssertEqual(AppleDailyLimit.met(after: first, nowMs: ms(31, 13), calendar: calendar).retries, 0)
    }

    func testTheLimitInOtherLanguagesNeedsAnAnswerBefore() {
        var guess = AppleLimitGuess()
        XCTAssertFalse(guess.failed(exitError: true, english: false))
        XCTAssertFalse(guess.failed(exitError: true, english: false), "nothing was answered")
        guess.answered()
        XCTAssertFalse(guess.failed(exitError: true, english: false), "the first failure")
        XCTAssertTrue(guess.failed(exitError: true, english: false))
        guess.answered()
        XCTAssertFalse(guess.failed(exitError: true, english: true))
        XCTAssertFalse(guess.failed(exitError: true, english: true), "in English the words say it")
        guess.answered()
        XCTAssertFalse(guess.failed(exitError: false, english: false))
        XCTAssertFalse(guess.failed(exitError: true, english: false))
    }

    func testTheSpread() {
        func frame(_ id: Int64, second: Int64, window: String = "w") -> SemanticIndexQueries.PendingFrame {
            SemanticIndexQueries.PendingFrame(
                frameID: id, videoID: 0, frameIndexInSegment: 0, createdAtMs: second * 1000, bundleID: "app", windowName: window)
        }
        // 1 is beside a described screen, 2 four minutes from it, 3 far off, 4 beside 3, 5 another window beside the described one.
        let waiting = [frame(1, second: 1_060), frame(2, second: 1_240), frame(3, second: 5_000), frame(4, second: 5_010), frame(5, second: 1_000, window: "x")]
        let described = [SemanticIndexQueries.DescribedContext(createdAtMs: 1_000_000, bundleID: "app", windowName: "w", browserUrl: nil)]
        XCTAssertEqual(AppleSpread.order(waiting, described: described).map(\.frameID), [3, 5, 2, 1, 4])
    }

    func testOnByDefaultOnlyWhereAppleDescribes() {
        XCTAssertEqual(SemanticIndexGate.mode(stored: nil, hasModel: true, onByDefault: true), .on)
        XCTAssertEqual(SemanticIndexGate.mode(stored: nil, hasModel: true), .shadow)
        XCTAssertEqual(SemanticIndexGate.mode(stored: "shadow", hasModel: true, onByDefault: true), .shadow)
        XCTAssertEqual(SemanticIndexGate.mode(stored: "off", hasModel: true, onByDefault: true), .off)
        XCTAssertEqual(SemanticIndexGate.mode(stored: nil, hasModel: false, onByDefault: true), .off)
    }
}
