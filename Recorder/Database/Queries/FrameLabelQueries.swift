import Foundation
import RecorderShared
import SQLCipher

/// What the on-device classifier says about one frame.
public struct FrameLabel: Sendable, Equatable {
    public let frameID: Int64
    /// Nil if the classifier is unsure. This is the one to use.
    public let activity: String?
    /// Its best guess all the same, often wrong. For judging the classifier only.
    public let guess: String
    public let confidence: Double
    /// Between 0 and 1. It misses many sensitive screens, so a low value never means that a screen is harmless.
    public let sensitive: Double
    /// Between 0 and 1, compared with `previousFrameID`.
    public let sameTask: Double?
    public let previousFrameID: Int64?
    public let model: String

    public init(
        frameID: Int64, activity: String?, guess: String, confidence: Double, sensitive: Double,
        sameTask: Double?, previousFrameID: Int64?, model: String
    ) {
        (self.frameID, self.activity, self.guess, self.confidence) = (frameID, activity, guess, confidence)
        (self.sensitive, self.sameTask, self.previousFrameID, self.model) = (sensitive, sameTask, previousFrameID, model)
    }
}

/// What the classifier reads of one frame, as saved: the same that its model was trained on.
public struct FrameLabelSource: Sendable {
    public struct Line: Sendable, Equatable {
        public let text: String
        /// As a share of the frame's height.
        public let height: Double
    }

    public let time: Date
    public let bundleID, title, url: String?
    /// The main text's lines in reading order. Menu bar, dock and redacted lines are left out.
    public let lines: [Line]
}

enum FrameLabelQueries {
    static func unlabelled(db: OpaquePointer, since: Date, excluding: Set<Int64>, limit: Int) throws -> [Int64] {
        let skip = excluding.map(String.init).joined(separator: ",")
        // The + keeps SQLite on the date index: by status it would visit the whole history.
        let sql = """
            SELECT f.id FROM frame f
            WHERE f.createdAt >= ? AND +f.processingStatus IN (2, 5, 6, 7, 8) AND f.redactionReason IS NULL
              AND f.id NOT IN (\(skip))
              AND NOT EXISTS (SELECT 1 FROM frame_label l WHERE l.frameId = f.id)
              AND (SELECT COUNT(*) FROM node n WHERE n.frameId = f.id) >= 3
            ORDER BY f.createdAt, f.id LIMIT ?;
            """
        return try run(db, sql) { statement in
            sqlite3_bind_int64(statement, 1, Int64(since.timeIntervalSince1970 * 1000))
            sqlite3_bind_int(statement, 2, Int32(limit))
            var ids: [Int64] = []
            while sqlite3_step(statement) == SQLITE_ROW { ids.append(sqlite3_column_int64(statement, 0)) }
            return ids
        }
    }

    static func count(db: OpaquePointer) throws -> Int {
        let sql = "SELECT COUNT(*) FROM frame_label;"
        return try run(db, sql) { statement in
            guard sqlite3_step(statement) == SQLITE_ROW else { throw failure(db, sql) }
            return Int(sqlite3_column_int64(statement, 0))
        }
    }

    static func source(db: OpaquePointer, frameID: Int64) throws -> FrameLabelSource? {
        let sql = """
            SELECT f.createdAt, s.bundleID, s.windowName, s.browserUrl, c.c0
            FROM frame f
            JOIN doc_segment d ON d.frameId = f.id
            JOIN searchRanking_content c ON c.id = d.docid
            LEFT JOIN segment s ON s.id = f.segmentId
            WHERE f.id = ? AND f.redactionReason IS NULL LIMIT 1;
            """
        func text(_ statement: OpaquePointer, _ n: Int32) -> String? {
            sqlite3_column_text(statement, n).map { String(cString: $0) }
        }
        guard let head = try run(db, sql, { statement -> (Int64, String?, String?, String?, String)? in
            sqlite3_bind_int64(statement, 1, frameID)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            return (sqlite3_column_int64(statement, 0), text(statement, 1), text(statement, 2), text(statement, 3), text(statement, 4) ?? "")
        }) else { return nil }
        // Offsets were counted in Swift's characters, so they are cut here and not with SQL.
        let main = Array(head.4)
        let lines = try run(db, "SELECT textOffset, textLength, height FROM node WHERE frameId = ? AND encryptedText IS NULL ORDER BY nodeOrder;") {
            statement -> [FrameLabelSource.Line] in
            sqlite3_bind_int64(statement, 1, frameID)
            var lines: [FrameLabelSource.Line] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                let start = Int(sqlite3_column_int64(statement, 0)), length = Int(sqlite3_column_int64(statement, 1))
                // Past the main text are the menu bar and the dock.
                guard start >= 0, length >= 0, start + length <= main.count else { continue }
                lines.append(.init(text: String(main[start..<start + length]), height: sqlite3_column_double(statement, 2)))
            }
            return lines
        }
        return FrameLabelSource(
            time: Date(timeIntervalSince1970: Double(head.0) / 1000), bundleID: head.1, title: head.2, url: head.3, lines: lines)
    }

    /// A second label for the same frame replaces the first.
    static func set(db: OpaquePointer, _ label: FrameLabel, now: Date = Date()) throws {
        let sql = """
            INSERT OR REPLACE INTO frame_label
            (frameId, activity, guess, confidence, sensitive, sameTask, previousFrameId, model, labelledAt)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
        try run(db, sql) { statement in
            sqlite3_bind_int64(statement, 1, label.frameID)
            bind(statement, 2, label.activity)
            bind(statement, 3, label.guess)
            sqlite3_bind_double(statement, 4, label.confidence)
            sqlite3_bind_double(statement, 5, label.sensitive)
            if let same = label.sameTask { sqlite3_bind_double(statement, 6, same) }
            if let previous = label.previousFrameID { sqlite3_bind_int64(statement, 7, previous) }
            bind(statement, 8, label.model)
            sqlite3_bind_int64(statement, 9, Int64(now.timeIntervalSince1970 * 1000))
            guard sqlite3_step(statement) == SQLITE_DONE else { throw failure(db, sql) }
        }
    }

    static func get(db: OpaquePointer, frameID: Int64) throws -> FrameLabel? {
        let sql = """
            SELECT activity, guess, confidence, sensitive, sameTask, previousFrameId, model FROM frame_label WHERE frameId = ?;
            """
        return try run(db, sql) { statement in
            sqlite3_bind_int64(statement, 1, frameID)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            func text(_ n: Int32) -> String? { sqlite3_column_text(statement, n).map { String(cString: $0) } }
            func isNull(_ n: Int32) -> Bool { sqlite3_column_type(statement, n) == SQLITE_NULL }
            return FrameLabel(
                frameID: frameID, activity: text(0), guess: text(1) ?? "", confidence: sqlite3_column_double(statement, 2),
                sensitive: sqlite3_column_double(statement, 3), sameTask: isNull(4) ? nil : sqlite3_column_double(statement, 4),
                previousFrameID: isNull(5) ? nil : sqlite3_column_int64(statement, 5), model: text(6) ?? "")
        }
    }

    private static func run<T>(_ db: OpaquePointer, _ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure(db, sql) }
        return try body(statement)
    }

    /// What is not bound is NULL.
    private static func bind(_ statement: OpaquePointer, _ n: Int32, _ text: String?) {
        guard let text else { return }
        sqlite3_bind_text(statement, n, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }

    private static func failure(_ db: OpaquePointer, _ sql: String) -> DatabaseError {
        .queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
    }
}
