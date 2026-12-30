import XCTest
import SQLCipher
import RecorderShared
@testable import RecorderDatabase

/// `SemanticIndexQueries.selectDescribedFrames`: which descriptions may be reused for another frame.
final class SemanticDescribedFramesTests: XCTestCase {
    private var db: OpaquePointer!
    private let hour: Int64 = 3_600_000
    private let now: Int64 = 1_000 * 3_600_000

    override func setUp() async throws {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(":memory:", &handle), SQLITE_OK)
        db = handle
        try await MigrationRunner(db: db).runMigrations()
        try exec("PRAGMA foreign_keys = OFF;")
        try exec("INSERT INTO segment (id, bundleID, startDate, endDate, windowName, type) VALUES (1, 'app', \(now - hour), \(now), 'w', 0);")
        try exec("INSERT INTO segment (id, bundleID, startDate, endDate, windowName, type) VALUES (2, 'other', \(now - hour), \(now), 'w', 0);")
    }

    override func tearDown() {
        sqlite3_close(db)
        db = nil
    }

    func testOnlyFramesTheCloudModelDescribedItselfAreCandidates() throws {
        try frame(11, at: now - 60_000)
        try frame(12, at: now - 50_000)                  // sibling or reused: described, but never sent
        try frame(13, at: now - 40_000, status: 5)       // local baseline
        try frame(14, at: now - 30_000, segment: 2)      // another app
        try frame(15, at: now - 30 * hour)               // too old
        try frame(16, at: now - 20_000, redacted: true)
        try frame(17, at: now - 10_000)                  // sent, but only the failed request carried it
        try frame(111, at: now + 5_000)                  // contains the digits of 11 and was never sent
        try request([11, 13, 14, 15, 16], status: "success")
        try request([17], status: "failed")
        try request([12], status: "success", lane: "search")

        let found = try SemanticIndexQueries.selectDescribedFrames(db: db, bundleID: "app", aroundMs: now, spanMs: 24 * hour, limit: 40)
        XCTAssertEqual(found.map(\.frameID), [11])
        XCTAssertEqual(try SemanticIndexQueries.getDescription(db: db, frameID: 11), "description 11")
        XCTAssertNil(try SemanticIndexQueries.getDescription(db: db, frameID: 999))
    }

    func testNearestInTimeFirstOnBothSides() throws {
        for (id, offset) in [(21, -9_000), (22, -2_000), (23, 1_000), (24, 5_000)] as [(Int64, Int64)] {
            try frame(id, at: now + offset)
        }
        try request([21, 22, 23, 24], status: "partial")
        let found = try SemanticIndexQueries.selectDescribedFrames(db: db, bundleID: "app", aroundMs: now, spanMs: hour, limit: 3)
        XCTAssertEqual(found.map(\.frameID), [23, 22, 24])
    }

    func testACopyIsNoCandidateAndAGoneFrameGetsNoWords() throws {
        try frame(31, at: now - 1_000)
        try request([31], status: "partial")
        try SemanticIndexQueries.writeDescription(db: db, frameID: 31, description: "copied words", indexedAtMs: now + 60_000, isCopy: true)
        XCTAssertEqual(try SemanticIndexQueries.selectDescribedFrames(db: db, bundleID: "app", aroundMs: now, spanMs: hour, limit: 3).map(\.frameID), [])
        XCTAssertThrowsError(try SemanticIndexQueries.writeDescription(db: db, frameID: 999, description: "orphan", indexedAtMs: now))
        XCTAssertNil(try SemanticIndexQueries.getDescription(db: db, frameID: 999))
    }

    // MARK: - Helpers

    private func frame(_ id: Int64, at createdAt: Int64, segment: Int64 = 1, status: Int = 2, redacted: Bool = false) throws {
        try exec("""
            INSERT INTO frame (id, createdAt, imageFileName, segmentId, semanticStatus, semanticIndexedAt, redactionReason)
            VALUES (\(id), \(createdAt), '', \(segment), \(status), \(now + 60_000), \(redacted ? "'private'" : "NULL"));
            """)
        try exec("INSERT INTO semanticRanking (rowid, description) VALUES (\(id), 'description \(id)');")
        try exec("INSERT INTO semantic_doc_frame (docid, frameId, createdAt) VALUES (\(id), \(id), 0);")
    }

    private func request(_ ids: [Int64], status: String, lane: String = "fresh") throws {
        try exec("""
            INSERT INTO semantic_index_requests (requestedAt, frameIds, frameCount, lane, status)
            VALUES (\(now + 50_000), '[\(ids.map(String.init).joined(separator: ","))]', \(ids.count), '\(lane)', '\(status)');
            """)
    }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
    }
}
