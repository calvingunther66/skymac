import XCTest
@testable import Recorder

final class HealthStateTests: XCTestCase {
    private func reading(
        hasStats: Bool? = true, isOn: Bool = true, isDegraded: Bool = false, isPaused: Bool = false, unread: Int = 0, held: Int = 0,
        note: String? = nil, stalledSince: Date? = nil
    ) -> HealthState.TextReading {
        HealthState.reading(
            hasStats: hasStats, isOn: isOn, isDegraded: isDegraded, isPaused: isPaused, unread: unread, held: held, note: note,
            stalledSince: stalledSince)
    }

    func testARunningOrFailedQueryIsNeverUpToDate() {
        XCTAssertEqual(reading(hasStats: nil), .checking)
        XCTAssertEqual(reading(hasStats: false), .unreadable)
        XCTAssertEqual(reading(), .upToDate)
    }

    func testWaitingForPowerIsNotStopped() {
        XCTAssertEqual(reading(unread: 40, held: 40, note: "older"), .waiting("older"))
        XCTAssertEqual(reading(isPaused: true, unread: 3, note: "Paused in Low Power Mode."), .waiting("Paused in Low Power Mode."))
        XCTAssertEqual(reading(unread: 3, held: 1), .reading)
        // Paused with nothing to read is not waiting for anything.
        XCTAssertEqual(reading(isPaused: true, note: "Paused in Low Power Mode."), .upToDate)
    }

    func testStoppedReadingIsSaid() {
        let note = "No text has been read since 10:42. Starting again."
        XCTAssertEqual(reading(unread: 9, note: note), .stopped(note))
        var state = HealthState()
        state.text = reading(isDegraded: true, unread: 9)
        state.descriptions = .loading
        XCTAssertEqual(state.verdict.words, "Text reading has stopped.")
        XCTAssertTrue(state.verdict.isTrouble)
    }

    func testAllIsWellOnlyOnceItIsKnown() {
        var state = HealthState()
        XCTAssertEqual(state.verdict.words, "Checking…")
        state.text = .upToDate
        XCTAssertEqual(state.verdict.words, "All is well.")
        state.buffered = .failed
        XCTAssertTrue(state.verdict.isTrouble)
        state.buffered = .ready(0)
        state.interrupted = true
        state.descriptions = .failed
        XCTAssertEqual(state.verdict.words, "The recording can’t be saved and descriptions can’t be checked.")
    }

    func testDescriptionsThatWaitAfterFailuresAreNotWell() {
        var state = HealthState()
        state.text = .upToDate
        state.descriptions = .ready(.init(
            indexed: 0, eligibleTotal: 1, backfillRequestsToday: 0, dailyBackfillBudget: 1, isEnabled: true, status: .waiting))
        XCTAssertEqual(state.verdict.words, "Descriptions are waiting after failures.")
        XCTAssertTrue(state.verdict.isTrouble)
    }

    func testTwelveHoursOfTenMinuteBarsOldestFirst() {
        let bars = HealthState.bars([0: 2, 9: 1, 10: 5, 719: 7, 720: 100, -1: 100])
        XCTAssertEqual(bars.count, 72)
        XCTAssertEqual(bars.last, 3)
        XCTAssertEqual(bars[70], 5)
        XCTAssertEqual(bars.first, 7)
    }
}

@MainActor
final class ScreenHistoryWordsTests: XCTestCase {
    func testDurationsAndGrowthHaveUnits() {
        XCTAssertEqual(ScreenHistoryWords.duration(45), "45 s")
        XCTAssertEqual(ScreenHistoryWords.duration(3 * 3600 + 120), "3 h 2 min")
        let day = DailyDataPoint(date: Date(timeIntervalSince1970: 0), value: 1_000_000)
        XCTAssertNil(ScreenHistoryWords.growth([day]))
        XCTAssertNotNil(ScreenHistoryWords.growth(Array(repeating: day, count: 7)))
    }

    func testAnEmptyRangeOnlyPromisesWhatIsTrue() {
        func words(_ hasActivity: Bool?, recording: Bool) -> String {
            ScreenHistoryRange.appUsageEmptyStateCopy(rangeLabel: "Today", hasRecordedActivity: hasActivity, isRecording: recording).message
        }
        XCTAssertEqual(words(false, recording: false), "Start recording to see time per app.")
        XCTAssertEqual(words(nil, recording: false), "")
        XCTAssertTrue(words(true, recording: true).hasPrefix("Nothing was recorded for Today."))
    }

    func testTheMapFillsItsSpaceInProportion() {
        let space = CGRect(x: 0, y: 0, width: 400, height: 200)
        let places = AppMap.places([4, 2, 1, 1], in: space)
        XCTAssertEqual(places.count, 4)
        XCTAssertEqual(places.map { $0.width * $0.height }.reduce(0, +), space.width * space.height, accuracy: 0.5)
        XCTAssertEqual(places[0].width * places[0].height, space.width * space.height / 2, accuracy: 0.5)
    }
}
