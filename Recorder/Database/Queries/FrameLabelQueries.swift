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

enum FrameLabelQueries {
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
