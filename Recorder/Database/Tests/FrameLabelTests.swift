import RecorderShared
import SQLCipher
import XCTest
@testable import RecorderDatabase

final class FrameLabelTests: XCTestCase {
    private var db: OpaquePointer!

    override func setUp() async throws {
        sqlite3_open(":memory:", &db)
        sqlite3_exec(db, "PRAGMA foreign_keys=ON;", nil, nil, nil)
        try await MigrationRunner(db: db).runMigrations()
    }

    override func tearDown() {
        sqlite3_close(db)
        db = nil
    }

    private func label(_ frame: Int64, activity: String?) -> FrameLabel {
        FrameLabel(
            frameID: frame, activity: activity, guess: "media", confidence: 0.4, sensitive: 0.1, sameTask: nil, previousFrameID: nil, model: "m")
    }

    func testALabelIsReplacedAndGoesWithItsFrame() async throws {
        let segment = try AppSegmentQueries.insert(
            db: db, bundleID: "a.b", startDate: Date(), endDate: Date(), windowName: nil, browserUrl: nil, type: 0)
        let frame = try FrameQueries.insert(db: db, frame: FrameReference(
            id: FrameID(value: 0), timestamp: Date(), segmentID: AppSegmentID(value: segment), videoID: VideoSegmentID(value: 0),
            frameIndexInSegment: 0, metadata: .empty))
        try FrameLabelQueries.set(db: db, label(frame, activity: "email"))
        try FrameLabelQueries.set(db: db, label(frame, activity: nil))
        XCTAssertEqual(try FrameLabelQueries.get(db: db, frameID: frame), label(frame, activity: nil))
        XCTAssertEqual(sqlite3_exec(db, "DELETE FROM frame WHERE id = \(frame);", nil, nil, nil), SQLITE_OK)
        XCTAssertNil(try FrameLabelQueries.get(db: db, frameID: frame))
        XCTAssertThrowsError(try FrameLabelQueries.set(db: db, label(999, activity: nil)), "no such frame")
        try await V27_FrameLabels().migrate(db: db)
    }
}
