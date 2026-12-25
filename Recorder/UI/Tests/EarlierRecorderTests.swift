import XCTest
@testable import Recorder

final class EarlierRecorderTests: XCTestCase {
    func testTakesSettingsOverUnderTheirNewNames() {
        let new = EarlierRecorder.settings(from: [
            "retentionDays": 365, "customRetraceDBLocation": "/Volumes/A/history", "retraceTimelineScale": 2,
            "SUFeedURL": "x", "NSWindow Frame a": "y", "showDockIcon": true, "milestone100": true, "retraceFontStyle": "default",
        ])
        XCTAssertEqual(new["retentionDays"] as? Int, 365)
        XCTAssertEqual(new["customHistoryLocation"] as? String, "/Volumes/A/history")
        XCTAssertEqual(new["recorderTimelineScale"] as? Int, 2)
        XCTAssertEqual(new.count, 3)
    }

    func testAdoptsOnce() throws {
        let name = "skymac.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: "adoptedEarlierRecorder")
        EarlierRecorder.adopt(into: defaults)
        XCTAssertEqual(defaults.persistentDomain(forName: name)?.count, 1)
    }
}
